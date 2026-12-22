import Foundation
import RecallCore
import RecallStorage
import os

struct SpokenLine: Sendable {
    let stream: AudioStream
    let startedAt: Date
    let words: TranscriptRedactor.Spoken

    init(stream: AudioStream, startedAt: Date, words: TranscriptRedactor.Spoken) {
        self.stream = stream
        self.startedAt = startedAt
        self.words = words
    }

    init(_ record: TranscriptRecord) {
        self.init(
            stream: record.stream,
            startedAt: record.startedAt,
            words: TranscriptRedactor.Spoken(redactedText: record.text, endedAt: record.endedAt)
        )
    }
}

final class HeardWords: Sendable {
    private struct Clip {
        let id: UUID
        let source: AudioSegment.Identity?
        let stream: AudioStream
        let deletes: Int
        var lines: [SpokenLine]
    }

    private struct Side {
        weak var worker: StreamWorker?
        weak var recorder: StreamRecorder?
    }

    private struct State {
        var clips: [Clip] = []
        var deletes: [AudioStream: Int] = [:]
        var sides: [AudioStream: Side] = [:]
    }

    private static let mostClips = 32
    private let redactor: TranscriptRedactor
    private let state = OSAllocatedUnfairLock<State>(uncheckedState: State())

    init(redactor: TranscriptRedactor = TranscriptRedactor()) {
        self.redactor = redactor
    }

    func join(_ worker: StreamWorker) {
        state.withLock { $0.sides[worker.stream, default: Side()].worker = worker }
    }

    func worker(for stream: AudioStream) -> StreamWorker? {
        state.withLock { $0.sides[stream]?.worker }
    }

    func listen(to recorder: StreamRecorder) {
        state.withLock { $0.sides[recorder.stream, default: Side()].recorder = recorder }
    }

    func recorder(for stream: AudioStream) -> StreamRecorder? {
        state.withLock { $0.sides[stream]?.recorder }
    }

    func lost(_ stream: AudioStream, from start: Date, to end: Date) {
        recorder(for: stream)?.losses.lost(from: start, to: end)
    }

    func mayMissWords(
        before start: Date,
        on stream: AudioStream,
        besides listenedTo: [Date] = []
    ) -> Bool {
        guard recorder(for: stream) != nil else { return true }
        let from = start.addingTimeInterval(-TranscriptRedactor.carriedSeconds)
        return [AudioStream.mic, .system].contains { side in
            recorder(for: side)?.losses.mayMiss(
                from: from,
                to: start,
                besides: side == stream ? [] : listenedTo,
                hasHeard: hasHeard
            ) == true
        }
    }

    func deletes(of stream: AudioStream) -> Int {
        state.withLock { $0.deletes[stream, default: 0] }
    }

    func hear(
        _ lines: [SpokenLine],
        stream: AudioStream,
        source: AudioSegment.Identity?,
        deletesBefore deletes: Int
    ) -> UUID {
        let id = UUID()
        state.withLock { state in
            let clip = Clip(
                id: id,
                source: source,
                stream: stream,
                deletes: deletes,
                lines: allowed(lines, stream: stream, deletes: deletes, in: state)
            )
            if let source { state.clips.removeAll { $0.source == source } }
            state.clips.append(clip)
            state.clips.removeFirst(max(0, state.clips.count - Self.mostClips))
        }
        return id
    }

    func replace(_ id: UUID, with lines: [SpokenLine]) {
        state.withLock { state in
            guard let index = state.clips.firstIndex(where: { $0.id == id }) else { return }
            let clip = state.clips[index]
            state.clips[index].lines = allowed(
                lines,
                stream: clip.stream,
                deletes: clip.deletes,
                in: state
            )
        }
    }

    func keepCuesOnly(of stream: AudioStream) {
        state.withLock { state in
            state.deletes[stream, default: 0] += 1
            for index in state.clips.indices where state.clips[index].stream == stream {
                state.clips[index].lines = cues(in: state.clips[index].lines)
            }
        }
    }

    func hasHeard(_ source: AudioSegment.Identity) -> Bool {
        state.withLock { $0.clips.contains { $0.source == source } }
    }

    func lines(besides id: UUID? = nil) -> [SpokenLine] {
        state.withLock { $0.clips.flatMap { $0.id == id ? [] : $0.lines } }
    }

    private func allowed(
        _ lines: [SpokenLine],
        stream: AudioStream,
        deletes: Int,
        in state: State
    ) -> [SpokenLine] {
        state.deletes[stream, default: 0] == deletes ? lines : cues(in: lines)
    }

    private func cues(in lines: [SpokenLine]) -> [SpokenLine] {
        lines.compactMap { redactor.maskingCue(from: $0) }
    }
}
