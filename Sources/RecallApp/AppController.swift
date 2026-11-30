import Foundation
import RecallCore
import RecallKit

/// The app's state and the switch changes, with no AppKit in sight.
///
/// Every change to the switches goes through `RecordingControl`, so the
/// CLI and the local server see exactly what the menu did. After any change
/// it calls `onChange` with the new `MenuState`; `AppDelegate` then redraws
/// the icon and writes `app-status.json`. Tests build one with a temporary
/// data folder and drive it directly.
@MainActor
final class AppController {
    let control: RecordingControl
    private(set) var state = MenuState()

    /// Called after every change, on the main thread.
    var onChange: (MenuState) -> Void = { _ in }

    init(control: RecordingControl) {
        self.control = control
        state.control = control.currentOrPaused()
        state.pausedUntil = state.control.pausedUntil
    }

    /// Runs one switch change and saves it to `control.json`.
    ///
    /// `now` is a parameter so tests can use a made-up clock for timed
    /// pauses. Any pause or resume you choose yourself, here or from the
    /// CLI or the server, cancels a timed pause (`RecordingState.paused`
    /// clears `pausedUntil`), so it can never resume behind your back later.
    func perform(_ action: ControlAction, now: Date = Date()) throws {
        switch action {
        case .pause:
            try save { $0.paused = true }
        case .resume:
            try save { $0.paused = false }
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

    /// Resumes recording when a timed pause has run its time. The app calls
    /// this every few seconds and right after the Mac wakes.
    ///
    /// It reads `control.json` itself, so a timed pause that someone ended
    /// or replaced from the CLI or the server is never resumed.
    func resumeIfTimedPauseEnded(now: Date = Date()) throws {
        guard try control.read().timedPauseIsOver(at: now) else { return }
        try save { saved in
            if saved.timedPauseIsOver(at: now) {
                saved.paused = false
            }
        }
    }

    /// `control.json` changed, maybe from `recall resume` in a terminal.
    func controlChanged(_ newState: RecordingState) {
        state.control = newState
        state.pausedUntil = newState.pausedUntil
        onChange(state)
    }

    /// Records one screen text tick.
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

    /// Changes one field of the state that has no rule of its own, such as
    /// the source lines or the away flag, and tells `onChange`.
    func update(_ change: (inout MenuState) -> Void) {
        change(&state)
        onChange(state)
    }

    private func save(_ change: (inout RecordingState) -> Void) throws {
        controlChanged(try control.update(change))
    }
}
