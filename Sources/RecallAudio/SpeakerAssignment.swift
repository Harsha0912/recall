import Foundation

public enum SpeakerAssignment {
    public static func speakerIDs(
        for segments: [TranscriptSegment],
        turns: [SpeakerTurn]
    ) -> [String?] {
        guard !segments.isEmpty, !turns.isEmpty else { return segments.map { _ in nil } }
        let byStart = turns.indices.sorted { turns[$0].start < turns[$1].start }
        var coverage = Array(repeating: TurnCoverage(), count: turns.count)
        var candidates = Array(repeating: 0..<0, count: segments.count)
        var first = 0
        for index in segments.indices.sorted(by: { segments[$0].start < segments[$1].start }) {
            let segment = segments[index]
            while first < byStart.count, turns[byStart[first]].end <= segment.start {
                first += 1
            }
            var lower = turns.count
            var upper = 0
            for i in byStart[first...] {
                let turn = turns[i]
                if turn.start >= segment.end { break }
                guard turn.end > segment.start else { continue }
                coverage[i].include(segment, in: turn)
                lower = min(lower, i)
                upper = max(upper, i + 1)
            }
            if lower < upper { candidates[index] = lower..<upper }
        }
        return zip(segments, candidates).map { segment, indices in
            var overlapBySpeaker: [String: TimeInterval] = [:]
            for index in indices {
                let turn = turns[index]
                let overlap = min(segment.end, turn.end) - max(segment.start, turn.start)
                if overlap > 0, !coverage[index].accountsForOverlap(of: segment, with: turn) {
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

    private struct TurnCoverage {
        var startCoveredUntil = -TimeInterval.infinity
        var endCoveredSince = TimeInterval.infinity

        mutating func include(_ segment: TranscriptSegment, in turn: SpeakerTurn) {
            if segment.start <= turn.start {
                startCoveredUntil = max(startCoveredUntil, min(segment.end, turn.end))
            }
            if segment.end >= turn.end {
                endCoveredSince = min(endCoveredSince, max(segment.start, turn.start))
            }
        }

        func accountsForOverlap(of segment: TranscriptSegment, with turn: SpeakerTurn) -> Bool {
            (segment.start < turn.start && segment.end < startCoveredUntil)
                || (segment.end > turn.end && segment.start > endCoveredSince)
        }
    }
}
