import Foundation
import RecallCore
import RecallKit
import RecallStorage

struct MenuState: Equatable {
    enum TickResult: Equatable {
        case recording
        case needsPermission
        case failed(String)
    }

    enum Phase: Equatable {
        case starting
        case recording
        case paused(until: Date?)
        case away
        case needsPermission
        case upgrading(UpgradeProgress)
        case error(String)
    }

    var control = RecordingState()
    var pausedUntil: Date?
    var isAway = false
    var lastTick: TickResult?
    var openFailure: String?
    var isDatabaseOpen = false
    var upgrade: UpgradeProgress?
    var momentCount: Int?
    var today: TodaySummary?
    var sourceLines: [String] = []
    var pauseHotKey: HotKeyCombo?
    var searchHotKey: HotKeyCombo?
    var contextHotKey: HotKeyCombo?
    var isServerEnabled = false
    var menuBarItemShown: Bool?
    var recordsPrivateWindows: Bool?
    var digestFailed = false
    var claudeLine: String?

    var phase: Phase {
        if let openFailure {
            return .error(openFailure)
        }
        if let upgrade, !isDatabaseOpen {
            return .upgrading(upgrade)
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

    var stateLine: String {
        switch phase {
        case .starting: "Starting…"
        case .recording: "Recording"
        case .paused(nil): "Paused"
        case .paused(let until?): "Paused until \(Self.time(until))"
        case .away: "Paused while the screen is locked"
        case .needsPermission: "Needs Accessibility permission"
        case .upgrading(let progress): progress.line
        case .error(let message): "Error: \(message)"
        }
    }

    var appStatus: (state: AppStatus.State, message: String?) {
        switch phase {
        case .starting: (.starting, nil)
        case .recording: (.recording, nil)
        case .paused: (.paused, nil)
        case .away: (.paused, "screen locked")
        case .needsPermission: (.needsPermission, nil)
        case .upgrading(let progress): (.starting, progress.line)
        case .error(let message): (.error, message)
        }
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
