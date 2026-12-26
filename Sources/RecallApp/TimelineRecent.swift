import Foundation
import RecallKit

enum RecentCapture: Equatable, Sendable {
    case recording
    case paused
    case screenOff
    case screenFailed
}

struct RecentReplay: Equatable, Sendable {
    static let spans: [TimeInterval] = [30, 300, 3_600]
    static let chunk: TimeInterval = 30
    static let overlap: TimeInterval = 120
    static let fullEvery: TimeInterval = 60
    static let savingLag: TimeInterval = 10
    static let speechLag: TimeInterval = 30
    static let liveHold: TimeInterval = 40

    var seconds: TimeInterval
    var live = true
    var end: Date?

    init(seconds: TimeInterval) {
        self.seconds = Self.snapped(seconds)
    }

    static func snapped(_ seconds: TimeInterval) -> TimeInterval {
        spans.min { abs($0 - seconds) < abs($1 - seconds) } ?? spans[0]
    }

    static func label(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60: "\(Int(seconds))s"
        case ..<3_600: "\(Int(seconds / 60))m"
        default: "\(Int(seconds / 3_600))h"
        }
    }

    static func phrase(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60: "the last \(Int(seconds)) seconds"
        case ..<3_600: "the last \(Int(seconds / 60)) minutes"
        default: "the last hour"
        }
    }

    static func title(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60: "Last \(Int(seconds)) seconds"
        case ..<3_600: "Last \(Int(seconds / 60)) minutes"
        default: "Last hour"
        }
    }

    var refresh: Duration {
        guard live else { return .seconds(15) }
        return switch seconds {
        case ..<60: .seconds(1)
        case ..<3_600: .seconds(2)
        default: .seconds(4)
        }
    }

    var wider: TimeInterval? { Self.spans.first { $0 > seconds } }

    func window(now: Date) -> RecentReplayWindow {
        let last = live ? now : min(end ?? now, now)
        return RecentReplayWindow(start: last.addingTimeInterval(-seconds), end: last)
    }

    static func chunk(of time: Date) -> Int {
        Int((time.timeIntervalSince1970 / chunk).rounded(.down))
    }

    static func span(of item: SearchItem) -> ClosedRange<Date>? {
        TimelinePeriod(item).map { $0.start...max($0.start, $0.end) }
    }

    static func merged(_ old: [SearchItem], tail: [SearchItem], from: Date, start: Date)
        -> [SearchItem]
    {
        let fresh = Set(tail.compactMap { TimelinePeriod($0)?.source })
        let kept = old.filter { item in
            guard let period = TimelinePeriod(item), !fresh.contains(period.source),
                let span = span(of: item)
            else { return false }
            return span.upperBound < from && span.upperBound >= start
        }
        return kept + tail
    }
}
