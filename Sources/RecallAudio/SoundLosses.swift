import Foundation
import RecallStorage
import os

final class SoundLosses: Sendable {
    private struct Gap {
        let from: Date
        let to: Date
    }

    private struct Clip {
        let identity: AudioSegment.Identity
        let from: Date
        let to: Date
    }

    private struct State {
        var knownFrom: Date
        var gaps: [Gap] = []
        var clips: [Clip] = []
        var arrivedThrough: Date?
        var missingSince: Date?
    }

    static let smallestGap: TimeInterval = 0.25
    private static let mostKept = 256
    private let state: OSAllocatedUnfairLock<State>

    init(knownFrom: Date = Date()) {
        state = OSAllocatedUnfairLock(initialState: State(knownFrom: knownFrom))
    }

    func began(at start: Date = Date()) {
        state.withLock { state in
            Self.add(Gap(from: min(start, state.missingSince ?? start), to: start), to: &state)
            state.missingSince = nil
            state.arrivedThrough = start
        }
    }

    func expected(at start: Date = Date()) {
        state.withLock { $0.missingSince = $0.missingSince ?? start }
    }

    func notExpected(at end: Date = Date()) {
        state.withLock { state in
            guard let since = state.missingSince else { return }
            Self.add(Gap(from: min(since, end), to: end), to: &state)
            state.missingSince = nil
        }
    }

    func arrived(from start: Date, to end: Date, afterGap: Bool) {
        state.withLock { state in
            let expected = state.arrivedThrough ?? start
            if afterGap || abs(start.timeIntervalSince(expected)) > Self.smallestGap {
                Self.add(Gap(from: min(start, expected), to: start), to: &state)
            }
            state.arrivedThrough = end
        }
    }

    func ended(at end: Date = Date()) {
        state.withLock { state in
            Self.add(Gap(from: .distantPast, to: end), to: &state)
            state.arrivedThrough = nil
        }
    }

    func lost(from start: Date = .distantPast, to end: Date = Date()) {
        state.withLock { Self.add(Gap(from: start, to: end), to: &$0) }
    }

    func saved(_ identity: AudioSegment.Identity, from start: Date, to end: Date) {
        state.withLock { state in
            state.clips.append(Clip(identity: identity, from: start, to: end))
            while state.clips.count > Self.mostKept {
                state.knownFrom = max(state.knownFrom, state.clips.removeFirst().to)
            }
        }
    }

    func mayMiss(
        from start: Date,
        to end: Date,
        besides listenedTo: [Date] = [],
        hasHeard: (AudioSegment.Identity) -> Bool
    ) -> Bool {
        let (missing, clips) = state.withLock { state in
            (
                start <= state.knownFrom
                    || state.arrivedThrough.map { $0 < end } == true
                    || state.missingSince.map { $0 <= end } == true
                    || state.gaps.contains { $0.from <= end && $0.to >= start },
                state.clips.filter { clip in
                    clip.from < end && clip.to >= start
                        && !listenedTo.contains { abs($0.timeIntervalSince(clip.from)) < 0.001 }
                }.map(\.identity)
            )
        }
        return missing || !clips.allSatisfy(hasHeard)
    }

    private static func add(_ gap: Gap, to state: inout State) {
        state.gaps.append(gap)
        while state.gaps.count > mostKept {
            state.knownFrom = max(state.knownFrom, state.gaps.removeFirst().to)
        }
    }
}
