import Foundation
import RecallCore
import RecallKit

struct TodayOverview: Equatable {
    struct Session: Equatable, Identifiable {
        var start: Date
        var end: Date
        var name: String
        var apps: [String]

        var id: Date { start }
    }

    struct AppTime: Equatable, Identifiable {
        var name: String
        var seconds: TimeInterval
        var fraction: Double

        var id: String { name }
    }

    enum Notice: Equatable {
        case closed
        case unreadable
        case paused
        case nothingYet

        var title: String {
            switch self {
            case .closed: "Your history is not open"
            case .unreadable: "Recall could not read today"
            case .paused: "Recording is paused"
            case .nothingYet: "Nothing recorded yet today"
            }
        }

        var message: String {
            switch self {
            case .closed:
                "Recall opens your history when it starts. If the Recall menu shows a problem, choose Retry there."
            case .unreadable:
                "Close this window and open it again. If it keeps happening, check the Recall menu."
            case .paused:
                "Choose Resume recording in the Recall menu to record your day again."
            case .nothingYet:
                "Recall saves the text on your screen as you work. Keep working, and your day shows up here."
            }
        }

        var systemImage: String {
            switch self {
            case .closed: "lock"
            case .unreadable: "exclamationmark.triangle"
            case .paused: "pause.circle"
            case .nothingYet: "sun.horizon"
            }
        }
    }

    static let appLimit = 8
    static let sessionAppLimit = 3

    var total: TimeInterval
    var sessions: [Session]
    var apps: [AppTime]

    init(moments: [Moment], away: [DateInterval]) {
        let dwell = DwellEstimator.seconds(for: moments, away: away)
        var seen: [UUID: (String, TimeInterval)] = [:]
        for (moment, seconds) in zip(moments, dwell) {
            seen[moment.id] = (moment.appName, seconds)
        }
        total = dwell.reduce(0, +)
        let names = moments.map(\.appName)
        apps = Array(Self.ranked(Array(zip(names, dwell))).prefix(Self.appLimit))
        sessions = SessionSplitter.split(moments).reversed().map { session in
            let used = Self.ranked(session.momentIDs.compactMap { seen[$0] })
            return Session(
                start: session.start,
                end: session.end,
                name: session.name,
                apps: used.prefix(Self.sessionAppLimit).map(\.name)
            )
        }
    }

    static func notice(
        isOpen: Bool,
        failed: Bool,
        isPaused: Bool,
        overview: TodayOverview?
    ) -> Notice? {
        guard isOpen else { return .closed }
        if failed { return .unreadable }
        guard let overview, overview.sessions.isEmpty else { return nil }
        return isPaused ? .paused : .nothingYet
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        guard minutes >= 1 else { return "under a minute" }
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    private static func ranked(_ entries: [(String, TimeInterval)]) -> [AppTime] {
        var totals: [String: TimeInterval] = [:]
        for (name, seconds) in entries where !name.isEmpty {
            totals[name, default: 0] += seconds
        }
        let longest = totals.values.max() ?? 0
        let apps = totals.filter { $0.value > 0 }.map { name, seconds in
            AppTime(name: name, seconds: seconds, fraction: seconds / longest)
        }
        return apps.sorted { ($1.seconds, $0.name) < ($0.seconds, $1.name) }
    }
}
