import Foundation
import RecallCore
import os

package struct PlaybackPlan: Equatable, Sendable {
    package let recording: Set<AudioStream>
    package let pausing: Set<AudioStream>

    package var warning: [String] {
        let lines = AudioStream.allCases.filter(recording.contains).map {
            pausing.contains($0)
                ? "\(Self.name($0)) recording pauses while sound plays."
                : "\(Self.name($0)) keeps recording without Recall's own sound."
        }
        guard recording.contains(where: { !pausing.contains($0) }) else { return lines }
        return lines + [
            "If Recall's sound can no longer be left out, playback stops and asks again."
        ]
    }

    package var status: [String] {
        AudioStream.allCases.filter { recording.contains($0) && pausing.contains($0) }.map {
            "\(Self.name($0)) paused while Recall plays sound"
        }
    }

    private static func name(_ stream: AudioStream) -> String {
        stream == .mic ? "Microphone" : "System audio"
    }
}

package final class PreviewAudioGate: Sendable {
    package static let shared = PreviewAudioGate()

    package enum Start {
        case playing(Playback)
        case changed(PlaybackPlan)
        case failed
    }

    package final class Playback: Sendable {
        private let gate: PreviewAudioGate
        private let id: Int

        fileprivate init(gate: PreviewAudioGate, id: Int) {
            self.gate = gate
            self.id = id
        }

        deinit {
            gate.finish(id, played: true)
        }
    }

    private struct Lease {
        var start: ContinuousClock.Instant
        var pausing: Set<AudioStream>
    }

    private struct State {
        var nextID = 0
        var leases: [Int: Lease] = [:]
        var everything: [AudioStream: [ClosedRange<ContinuousClock.Instant>]] = [:]
        var unflagged: [AudioStream: [ClosedRange<ContinuousClock.Instant>]] = [:]
        var systemLeftOutFrom: ContinuousClock.Instant?

        func plan(recording: Set<AudioStream>, at now: ContinuousClock.Instant) -> PlaybackPlan {
            let leftOut = systemLeftOutFrom.map { $0 <= now } ?? false
            return PlaybackPlan(recording: recording, pausing: leftOut ? [.mic] : [.mic, .system])
        }

        mutating func open(pausing: Set<AudioStream>, at start: ContinuousClock.Instant) -> Int {
            nextID += 1
            leases[nextID] = Lease(start: start, pausing: pausing)
            return nextID
        }

        private static func covering(
            _ a: ClosedRange<ContinuousClock.Instant>,
            _ b: ClosedRange<ContinuousClock.Instant>
        ) -> ClosedRange<ContinuousClock.Instant> {
            min(a.lowerBound, b.lowerBound)...max(a.upperBound, b.upperBound)
        }

        static func remember(
            _ range: ClosedRange<ContinuousClock.Instant>,
            in ranges: inout [ClosedRange<ContinuousClock.Instant>]
        ) {
            var combined = range
            while let previous = ranges.last, previous.overlaps(combined) {
                ranges.removeLast()
                combined = covering(previous, combined)
            }
            ranges.append(combined)
            if ranges.count > 64 {
                let oldest = ranges.removeFirst()
                ranges[0] = covering(oldest, ranges[0])
            }
        }
    }

    private enum Opening {
        case opened(Int)
        case changed(PlaybackPlan)
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let clock: @Sendable () -> ContinuousClock.Instant

    init(clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.clock = clock
    }

    func systemLeavesOutRecall(from instant: ContinuousClock.Instant?) {
        state.withLock { $0.systemLeftOutFrom = instant }
    }

    package func plan(recording: Set<AudioStream>) -> PlaybackPlan {
        state.withLock { $0.plan(recording: recording, at: clock()) }
    }

    package func start(_ play: () -> Bool) -> Playback? {
        let id = state.withLock { $0.open(pausing: Set(AudioStream.allCases), at: clock()) }
        return begin(id, play)
    }

    package func start(
        confirmed: PlaybackPlan,
        recording: Set<AudioStream>,
        _ play: () -> Bool
    ) -> Start {
        let opening = state.withLock { state -> Opening in
            let current = state.plan(recording: recording, at: clock())
            guard current == confirmed else { return .changed(current) }
            return .opened(state.open(pausing: current.pausing, at: clock()))
        }
        switch opening {
        case .changed(let plan): return .changed(plan)
        case .opened(let id): return begin(id, play).map(Start.playing) ?? .failed
        }
    }

    private func begin(_ id: Int, _ play: () -> Bool) -> Playback? {
        guard play() else {
            finish(id, played: false)
            return nil
        }
        return Playback(gate: self, id: id)
    }

    private func finish(_ id: Int, played: Bool) {
        state.withLock { state in
            guard let lease = state.leases.removeValue(forKey: id), played else { return }
            let end = clock() + .milliseconds(500)
            let range = min(lease.start, end)...max(lease.start, end)
            for stream in AudioStream.allCases {
                if lease.pausing.contains(stream) {
                    State.remember(range, in: &state.everything[stream, default: []])
                } else {
                    State.remember(range, in: &state.unflagged[stream, default: []])
                }
            }
        }
    }

    func excludes(_ piece: AudioSamples, in stream: AudioStream = .mic) -> Bool {
        excludedParts(of: piece, in: stream) != nil
    }

    func excludedParts(of batch: AudioSamples, in stream: AudioStream) -> IndexSet? {
        state.withLock { state in
            let everything = state.everything[stream] ?? []
            let unflagged = state.unflagged[stream] ?? []
            guard !state.leases.isEmpty || !everything.isEmpty || !unflagged.isEmpty else {
                return nil
            }
            let pausedSince = state.leases.values.filter { $0.pausing.contains(stream) }
                .map(\.start).min()
            let playingSince = state.leases.values.map(\.start).min()
            var excluded: IndexSet?
            for index in 0..<batch.partCount {
                let piece = batch.part(index)
                let since = piece.leavesOutRecall ? pausedSince : playingSince
                let overlaps = { (range: ClosedRange<ContinuousClock.Instant>) in
                    range.lowerBound < piece.heardUntil && piece.heardAt <= range.upperBound
                }
                if since.map({ $0 < piece.heardUntil }) ?? false
                    || everything.reversed().contains(where: overlaps)
                    || (!piece.leavesOutRecall && unflagged.reversed().contains(where: overlaps))
                {
                    if excluded == nil { excluded = IndexSet() }
                    excluded?.insert(index)
                }
            }
            return excluded
        }
    }
}
