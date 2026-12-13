import Foundation
import os

package final class PreviewAudioGate: Sendable {
    package static let shared = PreviewAudioGate()

    package final class Playback: Sendable {
        private let gate: PreviewAudioGate

        fileprivate init(gate: PreviewAudioGate) {
            self.gate = gate
        }

        deinit {
            gate.finish(played: true)
        }
    }

    private struct State {
        var players = 0
        var startedAt = ContinuousClock.now
        var heardUntil: ContinuousClock.Instant?
        var ranges: [ClosedRange<ContinuousClock.Instant>] = []

        private static func covering(
            _ a: ClosedRange<ContinuousClock.Instant>,
            _ b: ClosedRange<ContinuousClock.Instant>
        ) -> ClosedRange<ContinuousClock.Instant> {
            min(a.lowerBound, b.lowerBound)...max(a.upperBound, b.upperBound)
        }

        mutating func remember(_ range: ClosedRange<ContinuousClock.Instant>) {
            var combined = range
            while let previous = ranges.last, previous.overlaps(combined) {
                ranges.removeLast()
                combined = Self.covering(previous, combined)
            }
            ranges.append(combined)
            if ranges.count > 64 {
                let oldest = ranges.removeFirst()
                ranges[0] = Self.covering(oldest, ranges[0])
            }
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let clock: @Sendable () -> ContinuousClock.Instant

    init(clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.clock = clock
    }

    package func start(_ play: () -> Bool) -> Playback? {
        state.withLock { state in
            if state.players == 0 {
                state.startedAt = clock()
                state.heardUntil = nil
            }
            state.players += 1
        }
        guard play() else {
            finish(played: false)
            return nil
        }
        return Playback(gate: self)
    }

    private func finish(played: Bool) {
        state.withLock { state in
            if played { state.heardUntil = clock() + .milliseconds(500) }
            state.players -= 1
            guard state.players == 0, let end = state.heardUntil else { return }
            state.remember(min(state.startedAt, end)...max(state.startedAt, end))
        }
    }

    func excludes(_ piece: AudioSamples) -> Bool {
        state.withLock { state in
            if state.players > 0, state.startedAt < piece.heardUntil { return true }
            return state.ranges.reversed().contains {
                $0.lowerBound < piece.heardUntil && piece.heardAt <= $0.upperBound
            }
        }
    }
}
