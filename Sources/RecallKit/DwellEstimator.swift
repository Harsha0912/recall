import Foundation
import RecallCore

public enum DwellEstimator {
    public static let gapCap: TimeInterval = 300

    public static func seconds(
        for moments: [Moment],
        away: [DateInterval] = []
    ) -> [TimeInterval] {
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
            let counted = DateInterval(start: moment.timestamp, duration: seconds)
            let overlap = away.reduce(0.0) { total, stretch in
                total + (counted.intersection(with: stretch)?.duration ?? 0)
            }
            dwell[index] = max(seconds - overlap, 0)
        }
        return dwell
    }
}
