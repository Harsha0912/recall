import Foundation
import RecallCore

public struct WeekRollup: Sendable, Equatable {
    public private(set) var seconds: [String: TimeInterval] = [:]
    public private(set) var unassigned: TimeInterval = 0

    public var total: TimeInterval {
        seconds.values.reduce(unassigned, +)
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
