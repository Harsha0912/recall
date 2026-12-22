import Foundation
import RecallStorage
import os

final class RecentClips: Sendable {
    private struct State {
        var clips: [(clip: AudioSegment, savedAt: ContinuousClock.Instant)] = []
        var lead: TimeInterval
        var jumpSeen: ContinuousClock.Instant?
    }

    private static let slack: TimeInterval = 2
    private static let kept: Duration = .seconds(PausedSpeech.length)
    private static let jumpMatters: Duration = .seconds(PausedSpeech.length * 2)
    private let wallClock: @Sendable () -> Date
    private let steadyClock: @Sendable () -> ContinuousClock.Instant
    private let began: ContinuousClock.Instant
    private let state: OSAllocatedUnfairLock<State>

    init(
        wallClock: @escaping @Sendable () -> Date = { Date() },
        steadyClock: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.wallClock = wallClock
        self.steadyClock = steadyClock
        began = steadyClock()
        state = OSAllocatedUnfairLock(
            uncheckedState: State(lead: wallClock().timeIntervalSinceReferenceDate)
        )
    }

    func add(_ clip: AudioSegment) {
        let now = steadyClock()
        let lead = lead(at: now)
        state.withLock { state in
            Self.look(for: lead, at: now, in: &state)
            state.clips.append((clip, now))
        }
    }

    func pausedSpeech() -> PausedSpeech {
        let now = steadyClock()
        let pausedAt = wallClock()
        let lead = lead(at: now)
        let (saved, jumped) = state.withLock { state -> ([AudioSegment], Bool) in
            Self.look(for: lead, at: now, in: &state)
            return (state.clips.map(\.clip), state.jumpSeen != nil)
        }
        return PausedSpeech(
            pausedAt: pausedAt,
            saved: saved,
            misdated: saved.filter { jumped || $0.endedAt > pausedAt }
        )
    }

    private func lead(at now: ContinuousClock.Instant) -> TimeInterval {
        let passed = (now - began).components
        return wallClock().timeIntervalSinceReferenceDate
            - Double(passed.seconds) - Double(passed.attoseconds) / 1e18
    }

    private static func look(
        for lead: TimeInterval,
        at now: ContinuousClock.Instant,
        in state: inout State
    ) {
        if abs(lead - state.lead) > slack {
            state.jumpSeen = now
        } else if let seen = state.jumpSeen, now - seen > jumpMatters {
            state.jumpSeen = nil
        }
        state.lead = lead
        state.clips.removeAll { now - $0.savedAt > kept }
    }
}
