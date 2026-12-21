import Foundation

public enum SpeakerAssignment {
    public static func speakerIDs(
        for segments: [TranscriptSegment],
        turns: [SpeakerTurn]
    ) -> [String?] {
        segments.map { segment in
            var overlapBySpeaker: [String: TimeInterval] = [:]
            for turn in turns {
                let overlap = min(segment.end, turn.end) - max(segment.start, turn.start)
                if overlap > 0 {
                    overlapBySpeaker[turn.speakerID, default: 0] += overlap
                }
            }
            let best = overlapBySpeaker.max { left, right in
                left.value == right.value ? left.key > right.key : left.value < right.value
            }
            guard let id = best?.key, !id.allSatisfy(\.isWhitespace) else { return nil }
            return id
        }
    }
}
