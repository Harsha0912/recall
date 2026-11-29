import Foundation
import RecallCore
import RecallKit

/// Everything the menu and the menu bar icon show, as plain values.
///
/// `AppController` changes it and AppKit only draws it, so tests can check
/// "this state gives this menu" without opening a window.
struct MenuState: Equatable {
    /// What the last screen text tick said. A `.paused` tick is not kept,
    /// because `control` already says whether recording is paused.
    enum TickResult: Equatable {
        case recording
        case needsPermission
        case failed(String)
    }

    /// The one-word answer to "what is Recall doing?", in priority order.
    enum Phase: Equatable {
        case starting
        case recording
        case paused(until: Date?)
        /// Paused by the app itself because the screen is locked.
        case away
        case needsPermission
        case error(String)
    }

    /// The saved switches from `control.json`.
    var control = RecordingState()
    /// When a "Pause for 15 minutes" ends. Nil for an open-ended pause.
    var pausedUntil: Date?
    var isAway = false
    var lastTick: TickResult?
    /// Set when the database could not be opened. The menu offers Retry.
    var openFailure: String?
    /// True once the database is open, so delete items can work.
    var isDatabaseOpen = false
    var momentCount: Int?
    /// One "Name: status" line per source, from `LiveSources`.
    var sourceLines: [String] = []
    /// The pause hot key, shown next to the Pause item when registered.
    var pauseHotKey: HotKeyCombo?

    var phase: Phase {
        if let openFailure {
            return .error(openFailure)
        }
        if control.paused {
            return .paused(until: pausedUntil)
        }
        if isAway {
            return .away
        }
        switch lastTick {
        case nil: return .starting
        case .recording: return .recording
        case .needsPermission: return .needsPermission
        case .failed(let message): return .error(message)
        }
    }

    /// The state line at the top of the menu.
    var stateLine: String {
        switch phase {
        case .starting: "Starting…"
        case .recording: "Recording"
        case .paused(nil): "Paused"
        case .paused(let until?): "Paused until \(Self.time(until))"
        case .away: "Paused while the screen is locked"
        case .needsPermission: "Needs Accessibility permission"
        case .error(let message): "Error: \(message)"
        }
    }

    /// The state `app-status.json` reports, and its message.
    var appStatus: (state: AppStatus.State, message: String?) {
        switch phase {
        case .starting: (.starting, nil)
        case .recording: (.recording, nil)
        case .paused: (.paused, nil)
        case .away: (.paused, "screen locked")
        case .needsPermission: (.needsPermission, nil)
        case .error(let message): (.error, message)
        }
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
