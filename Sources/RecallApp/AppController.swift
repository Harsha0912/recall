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
    private var timedPause = TimedPause()

    /// Called after every change, on the main thread.
    var onChange: (MenuState) -> Void = { _ in }

    init(control: RecordingControl) {
        self.control = control
        state.control = control.currentOrPaused()
    }

    /// Runs one switch change and saves it to `control.json`.
    ///
    /// `now` is a parameter so tests can use a made-up clock for timed
    /// pauses. Any pause or resume you choose yourself cancels a timed
    /// pause, so it can never resume behind your back later.
    func perform(_ action: ControlAction, now: Date = Date()) throws {
        switch action {
        case .pause:
            timedPause.cancel()
            try save { $0.paused = true }
        case .resume:
            timedPause.cancel()
            try save { $0.paused = false }
        case .togglePause:
            try perform(state.control.paused ? .resume : .pause, now: now)
        case .pauseFor(let minutes):
            try save { $0.paused = true }
            timedPause.start(minutes: minutes, now: now)
            state.pausedUntil = timedPause.resumeAt
            onChange(state)
        case .toggleCallMode:
            try save { $0.callMode.toggle() }
        case .toggleVisualRecord:
            try save { $0.visualRecordEnabled.toggle() }
        }
    }

    /// Resumes recording when a timed pause has run its time. The app calls
    /// this every few seconds and right after the Mac wakes.
    func resumeIfTimedPauseEnded(now: Date = Date()) throws {
        guard timedPause.isDue(now: now) else { return }
        try perform(.resume, now: now)
    }

    /// `control.json` changed, maybe from `recall resume` in a terminal.
    func controlChanged(_ newState: RecordingState) {
        if !newState.paused {
            timedPause.cancel()
        }
        state.control = newState
        state.pausedUntil = timedPause.resumeAt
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
