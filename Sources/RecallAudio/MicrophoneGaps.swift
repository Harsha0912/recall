import Foundation
import os

final class MicrophoneGaps: Sendable {
    static let shortest: Duration = .seconds(AudioRecorder.shortestMicrophoneGap)

    private struct Mark {
        var date: Date
        var instant: ContinuousClock.Instant

        func missing(until end: ContinuousClock.Instant) -> TimeInterval? {
            let length = end - instant
            return length >= MicrophoneGaps.shortest ? length / .seconds(1) : nil
        }

        func gap(until end: ContinuousClock.Instant) -> ClosedRange<Date>? {
            missing(until: end).map { date...date.addingTimeInterval($0) }
        }
    }

    private struct State {
        var isOn = false
        var hasMicrophone = true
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

    private var mark: Mark { Mark(date: Date(), instant: now()) }

    var open: ClosedRange<Date>? {
        let instant = now()
        return state.withLock { $0.hasMicrophone ? $0.heard?.gap(until: instant) : nil }
    }

    func turnOn() {
        let mark = self.mark
        state.withLock { state in
            guard !state.isOn else { return }
            state = State(isOn: true, heard: mark)
        }
    }

    func turnOff() {
        state.withLock { $0 = State() }
    }

    func away() {
        let mark = self.mark
        state.withLock { if $0.isOn { $0.heard = mark } }
    }

    func starting(hasMicrophone: Bool) {
        let mark = self.mark
        let gap = state.withLock { state -> ClosedRange<Date>? in
            guard state.isOn else { return nil }
            let had = state.hasMicrophone
            state.hasMicrophone = hasMicrophone
            guard !hasMicrophone else { return nil }
            defer { state.heard = mark }
            return had ? state.heard?.gap(until: mark.instant) : nil
        }
        if let gap { report(gap) }
    }

    func hear(_ batch: AudioSamples) {
        for index in 0..<batch.partCount { hear(batch.part(index)) }
    }

    func hear(_ piece: AudioSamples.Part) {
        let length = (piece.heardUntil - piece.heardAt) / .seconds(1)
        let missing = state.withLock { state -> TimeInterval? in
            guard state.isOn else { return nil }
            defer {
                state.hasMicrophone = true
                state.heard = Mark(
                    date: piece.startedAt.addingTimeInterval(length),
                    instant: piece.heardUntil
                )
            }
            return state.heard?.missing(until: piece.heardAt)
        }
        if let missing { report(piece.startedAt.addingTimeInterval(-missing)...piece.startedAt) }
    }
}
