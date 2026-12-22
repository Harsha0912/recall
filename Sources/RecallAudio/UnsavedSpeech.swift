import Foundation
import RecallCore
import RecallStorage
import os

struct UnsavedSpeech: Sendable {
    let stream: AudioStream
    let clipStart: Date
    let startedAt: Date
    let samples: [Float]
    let isAllowed: @Sendable () -> Bool
}

enum UnsettledSpeech: Sendable {
    case settled
    case waiting
    case heard([UnsavedSpeech])
}

protocol HearsUnsavedSpeech: Sendable {
    func listen(to recorders: [StreamRecorder])
}

final class SpeechAccess: Sendable {
    private let ended = OSAllocatedUnfairLock(initialState: false)

    var isOpen: Bool { !ended.withLock { $0 } }

    func end() { ended.withLock { $0 = true } }
}

final class SoundOnItsWay: Sendable {
    private struct State {
        var starts: [Date] = []
        var arrivedThrough: Date
    }

    private let state: OSAllocatedUnfairLock<State>

    init(from start: Date = Date()) {
        state = OSAllocatedUnfairLock(initialState: State(arrivedThrough: start))
    }

    func add(_ start: Date) { state.withLock { $0.starts.append(start) } }

    func removeLast(_ start: Date) {
        state.withLock { state in
            if let index = state.starts.lastIndex(of: start) { state.starts.remove(at: index) }
        }
    }

    func removeFirst() {
        state.withLock { if !$0.starts.isEmpty { $0.starts.removeFirst() } }
    }

    func arrived(through date: Date) {
        state.withLock { $0.arrivedThrough = max($0.arrivedThrough, date) }
    }

    func mayBring(before date: Date, expectingMore: Bool) -> Bool {
        state.withLock { state in
            state.starts.contains { $0 < date } || (expectingMore && state.arrivedThrough < date)
        }
    }
}

struct ClosingClip: Sendable {
    let chunk: AudioChunk
    let session: Int
    let discards: Int
    let turn: Int
}

struct OtherSide: Sendable {
    struct Span: Sendable {
        let stream: AudioStream
        let from: Date
        let to: Date
        let own: AudioSegment.Identity?
    }

    static let lookBack = TranscriptRedactor.carriedSeconds + 2

    let lines: [SpokenLine]
    let clipStarts: [Date]
    let isComplete: Bool
    let isAllowed: @Sendable () -> Bool

    func includes(_ clip: AudioSegment) -> Bool {
        clipStarts.contains { abs($0.timeIntervalSince(clip.startedAt)) < 0.001 }
    }
}

extension StreamRecorder {
    nonisolated func unsettledSpeech(
        from start: Date,
        before end: Date,
        within limit: TimeInterval
    ) async -> UnsettledSpeech? {
        await withCheckedContinuation { continuation in
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<UnsettledSpeech?, Never>?>(
                initialState: continuation
            )
            let answer: @Sendable (UnsettledSpeech?) -> Void = { speech in
                let asked = waiting.withLock { asked in
                    defer { asked = nil }
                    return asked
                }
                asked?.resume(returning: speech)
            }
            let timer = Task {
                try? await Task.sleep(for: .seconds(limit))
                answer(nil)
            }
            Task {
                answer(await unsettledSpeech(from: start, before: end))
                timer.cancel()
            }
        }
    }
}
