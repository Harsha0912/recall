import Foundation
import os

final class MicrophoneGaps: Sendable {
    static let shortest: Duration = .seconds(AudioRecorder.shortestMicrophoneGap)

    private struct Mark {
        var date: Date
        var instant: ContinuousClock.Instant

        func gap(until end: ContinuousClock.Instant) -> ClosedRange<Date>? {
            let length = end - instant
            guard length >= MicrophoneGaps.shortest else { return nil }
            return date...date.addingTimeInterval(length / .seconds(1))
        }
    }

    private struct State {
        var isOn = false
        var wasAway = false
        var heard: Mark?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> ContinuousClock.Instant
    private let handler = OSAllocatedUnfairLock<@Sendable (ClosedRange<Date>) -> Void>(
        initialState: { _ in }
    )

    init(now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.now = now
    }

    func onGap(_ report: @escaping @Sendable (ClosedRange<Date>) -> Void) {
        handler.withLock { $0 = report }
    }

    private func report(_ gap: ClosedRange<Date>) {
        handler.withLock { $0 }(gap)
    }

    var open: ClosedRange<Date>? {
        let instant = now()
        return state.withLock { $0.heard?.gap(until: instant) }
    }

    func turnOn() {
        let mark = Mark(date: Date(), instant: now())
        state.withLock { state in
            guard !state.isOn else { return }
            state = State(isOn: true, heard: mark)
        }
    }

    func turnOff() {
        state.withLock { $0 = State() }
    }

    func away() {
        state.withLock { $0.wasAway = true }
    }

    func noMicrophone() {
        let instant = now()
        let gap = state.withLock { state -> ClosedRange<Date>? in
            defer { state.heard = nil }
            return state.heard?.gap(until: instant)
        }
        if let gap { report(gap) }
    }

    func hear(_ batch: AudioSamples) {
        for index in 0..<batch.partCount { hear(batch.part(index)) }
    }

    func hear(_ piece: AudioSamples.Part) {
        let gap = state.withLock { state -> ClosedRange<Date>? in
            guard state.isOn else { return nil }
            let gap = state.wasAway ? nil : state.heard?.gap(until: piece.heardAt)
            state.wasAway = false
            state.heard = Mark(
                date: piece.startedAt.addingTimeInterval(
                    (piece.heardUntil - piece.heardAt) / .seconds(1)
                ),
                instant: piece.heardUntil
            )
            return gap
        }
        if let gap { report(gap) }
    }
}
