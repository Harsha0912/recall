import Foundation
import RecallCore
import RecallKit
import RecallStorage

@MainActor
final class AppController {
    let control: RecordingControl
    private(set) var state = MenuState()
    private var lastScreenMomentID: UUID?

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
            try save { $0.paused = false }
        case .togglePause:
            let hourPause = ControlAction.pauseFor(minutes: MenuModel.hotKeyPauseMinutes)
            try perform(state.control.paused ? .resume : hourPause, now: now)
        case .pauseFor(let minutes):
            try save {
                $0.paused = true
                $0.pausedUntil = now.addingTimeInterval(Double(minutes) * 60)
            }
        case .toggleCallMode:
            try save { $0.callMode.toggle() }
        case .toggleVisualRecord:
            try save { $0.visualRecordEnabled.toggle() }
        case .toggleSteadySampling:
            try save { $0.visualTrial.steadySampling.toggle() }
        case .toggleKeepUnreadAddressLocally:
            try save { $0.visualTrial.keepUnreadAddressLocally.toggle() }
        }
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
        state.pausedUntil = newState.pausedUntil
        onChange(state)
    }

    func show(_ report: ScreenTextSource.Report) {
        switch report {
        case .captured(let outcome, let total):
            switch outcome {
            case .saved(let moment), .updated(let moment):
                lastScreenMomentID = moment.id
                state.lastScreenText = moment.updatedAt ?? moment.timestamp
            default: break
            }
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

    func clearScreenSave() {
        lastScreenMomentID = nil
        update { $0.lastScreenText = nil }
    }

    func verifyScreenSave(in moments: MomentStore, sameDatabase: () -> Bool) async {
        guard state.lastScreenText != nil, let id = lastScreenMomentID, sameDatabase() else {
            return
        }
        let exists = try? await Task.detached { try moments.rowID(for: id) != nil }.value
        guard exists == false, lastScreenMomentID == id, sameDatabase() else { return }
        clearScreenSave()
    }

    func update(_ change: (inout MenuState) -> Void) {
        change(&state)
        onChange(state)
    }

    private func save(_ change: (inout RecordingState) -> Void) throws {
        controlChanged(try control.update(change))
    }
}
