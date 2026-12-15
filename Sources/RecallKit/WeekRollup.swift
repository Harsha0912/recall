import Foundation
import RecallCore

public struct WeekRollup: Sendable, Equatable {
    public var seconds: [String: TimeInterval]
    public var unassigned: TimeInterval

    public init(seconds: [String: TimeInterval] = [:], unassigned: TimeInterval = 0) {
        self.seconds = seconds
        self.unassigned = unassigned
    }

    public var total: TimeInterval {
        seconds.values.reduce(unassigned, +)
    }

    public var ranked: [(key: String, seconds: TimeInterval)] {
        seconds
            .map { (key: $0.key, seconds: $0.value) }
            .sorted { $0.seconds == $1.seconds ? $0.key < $1.key : $0.seconds > $1.seconds }
    }

    public static func make(
        moments: [Moment],
        away: [DateInterval] = [],
        key: (Moment) -> String?
    ) -> WeekRollup {
        var rollup = WeekRollup()
        let estimates = DwellEstimator.seconds(for: moments, away: away)
        for (moment, dwell) in zip(moments, estimates) where dwell > 0 {
            if let name = key(moment), !name.isEmpty {
                rollup.seconds[name, default: 0] += dwell
            } else {
                rollup.unassigned += dwell
            }
        }
        return rollup
    }
}
