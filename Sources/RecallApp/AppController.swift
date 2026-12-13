import Foundation
import RecallCore
import RecallKit

struct DrivePauseSaveError: Error {
    static let message =
        "Recording held. Close Google sign-in, restore write access to control.json, then choose Resume recording in Recall."
}

@MainActor
final class AppController {
    let control: RecordingControl
    private(set) var state = MenuState()
    private var pendingDriveResume: LiveSources?
    private var releaseDriveHold: Task<Void, Never>?

    var onChange: (MenuState) -> Void = { _ in }

    init(control: RecordingControl) {
        self.control = control
        state.control = control.currentOrPaused()
        state.pausedUntil = state.control.pausedUntil
    }

    func perform(_ action: ControlAction, now: Date = Date()) throws {
        switch action {
        case .pause:
            try save { $0.paused = true }
        case .resume:
            let saved = try control.update { $0.paused = false }
            if let sources = pendingDriveResume {
                pendingDriveResume = nil
                releaseDriveHold = Task {
                    await sources.setDriveSignInPaused(false, control: control)
                }
            }
            controlChanged(saved)
        case .togglePause:
            try perform(state.control.paused ? .resume : .pause, now: now)
        case .pauseFor(let minutes):
            try save {
                $0.paused = true
                $0.pausedUntil = now.addingTimeInterval(Double(minutes) * 60)
            }
        case .toggleCallMode:
            try save { $0.callMode.toggle() }
        case .toggleVisualRecord:
            try save { $0.visualRecordEnabled.toggle() }
        }
    }

    func withDriveSignIn(sources: LiveSources, authorize: () async throws -> Void) async throws {
        guard pendingDriveResume == nil else { throw DrivePauseSaveError() }
        await releaseDriveHold?.value
        var resume = false
        try save { state in
            resume = !state.paused
            state.holdForDriveSignIn()
        }
        await sources.setDriveSignInPaused(true, control: control)
        do {
            try Task.checkCancellation()
            try await authorize()
            try Task.checkCancellation()
            if resume {
                try save { state in
                    if state.paused && !state.discardsBufferedMedia { state.paused = false }
                }
            }
        } catch {
            do {
                try save { state in
                    state.holdForDriveSignIn()
                    state.pausedUntil = nil
                }
            } catch {
                pendingDriveResume = sources
                controlChanged(state.control)
                throw DrivePauseSaveError()
            }
            await sources.setDriveSignInPaused(false, control: control)
            throw error
        }
        await sources.setDriveSignInPaused(false, control: control)
    }

    func pauseIfFirstLaunch(record: OnboardingRecord?) {
        guard record == nil else { return }
        try? perform(.pause)
    }

    func resumeIfTimedPauseEnded(now: Date = Date()) throws {
        guard try control.read().timedPauseIsOver(at: now) else { return }
        try save { saved in
            if saved.timedPauseIsOver(at: now) {
                saved.paused = false
            }
        }
    }

    func controlChanged(_ newState: RecordingState) {
        state.control = newState
        state.drivePauseRecovery = pendingDriveResume != nil
        if state.drivePauseRecovery {
            state.control.holdForDriveSignIn()
            state.control.pausedUntil = nil
        }
        state.pausedUntil = state.control.pausedUntil
        onChange(state)
    }

    func show(_ report: ScreenTextSource.Report) {
        switch report {
        case .captured(_, let total):
            state.lastTick = .recording
            state.momentCount = total
        case .paused:
            break
        case .needsPermission:
            state.lastTick = .needsPermission
        case .failed(let message):
            state.lastTick = .failed(message)
        }
        onChange(state)
    }

    func update(_ change: (inout MenuState) -> Void) {
        change(&state)
        onChange(state)
    }

    private func save(_ change: (inout RecordingState) -> Void) throws {
        controlChanged(try control.update(change))
    }
}
