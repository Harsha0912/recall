import Foundation

/// Picks the speaker for each transcript segment from the diarizer's turns.
///
/// A segment gets the speaker whose turns overlap it the longest. A segment
/// that no turn overlaps (the diarizer missed that speech) gets nil. Times on
/// both sides are relative to the same chunk.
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
            // Ties go to the alphabetically first ID, so the answer never
            // depends on dictionary order.
            let best = overlapBySpeaker.max { left, right in
                left.value == right.value ? left.key > right.key : left.value < right.value
            }
            return best?.key
        }
    }
}
