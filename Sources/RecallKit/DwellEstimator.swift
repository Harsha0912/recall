import Foundation
import RecallCore

public enum DwellEstimator {
    public static let gapCap: TimeInterval = 300

    public static func seconds(for moments: [Moment]) -> [TimeInterval] {
        let order = moments.indices.sorted { moments[$0].timestamp < moments[$1].timestamp }
        var dwell = Array(repeating: 0.0, count: moments.count)
        for (position, index) in order.enumerated() {
            let moment = moments[index]
            let end = max(moment.updatedAt ?? moment.timestamp, moment.timestamp)
            var seconds = end.timeIntervalSince(moment.timestamp)
            if position + 1 < order.count {
                let next = moments[order[position + 1]].timestamp
                seconds += min(max(next.timeIntervalSince(end), 0), gapCap)
            }
            dwell[index] = seconds
        }
        return dwell
    }
}
