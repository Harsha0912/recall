import Foundation
import RecallStorage

enum Conversations {
    static let silence: TimeInterval = 300

    static func starts(_ oldestFirst: [TranscriptRecord]) -> [Date] {
        var starts: [Date] = []
        var end = Date.distantPast
        for segment in oldestFirst {
            if segment.startedAt.timeIntervalSince(end) >= silence {
                starts.append(segment.startedAt)
            }
            end = max(end, segment.endedAt)
        }
        return starts
    }
}
