import Foundation
import RecallStorage
import os

final class ChunkQueue: Sendable {
    static let capacity = 40

    private struct Entry: Sendable {
        enum Work: Sendable {
            case chunk(AudioChunk)
            case finishStretches
        }
        var work: Work
        var generation: Int
    }

    private struct Waiting {
        var generation = 0
        var clips: [AudioSegment.Identity: AudioSegment] = [:]
        var handingOver = false
        var handOverWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let continuation: AsyncStream<Entry>.Continuation
    private let worker: Task<Void, Never>
    private let handler: any AudioChunkHandler
    private let waiting = OSAllocatedUnfairLock(initialState: Waiting())
    private let done = OSAllocatedUnfairLock(initialState: false)

    init(handler: any AudioChunkHandler) {
        let (entries, continuation) = AsyncStream.makeStream(
            of: Entry.self,
            bufferingPolicy: .bufferingOldest(Self.capacity)
        )
        self.continuation = continuation
        self.handler = handler
        let waiting = self.waiting
        let done = self.done
        worker = Task {
            defer { done.withLock { $0 = true } }
            for await entry in entries {
                await Self.run(entry, handler: handler, waiting: waiting)
            }
        }
    }

    private static func run(
        _ entry: Entry,
        handler: any AudioChunkHandler,
        waiting: OSAllocatedUnfairLock<Waiting>
    ) async {
        switch entry.work {
        case .finishStretches:
            guard entry.generation == waiting.withLock({ $0.generation }) else { return }
            await handler.finishStretches()
        case .chunk(let chunk):
            let handsOver = waiting.withLock { state in
                if let identity = chunk.audioSegment?.identity { state.clips[identity] = nil }
                state.handingOver = entry.generation == state.generation
                return state.handingOver
            }
            guard handsOver else { return }
            do {
                try await handler.handle(chunk)
            } catch {
                AudioLog.logger.error(
                    "chunk handler failed: \(String(describing: error), privacy: .public)"
                )
            }
            let waiters = waiting.withLock { state in
                state.handingOver = false
                defer { state.handOverWaiters = [] }
                return state.handOverWaiters
            }
            waiters.forEach { $0.resume() }
        }
    }

    @discardableResult
    func send(_ chunk: AudioChunk) -> Bool {
        let generation = waiting.withLock { state in
            if let clip = chunk.audioSegment, let identity = clip.identity {
                state.clips[identity] = clip
            }
            return state.generation
        }
        if case .dropped = continuation.yield(Entry(work: .chunk(chunk), generation: generation)) {
            if let identity = chunk.audioSegment?.identity {
                waiting.withLock { $0.clips[identity] = nil }
            }
            AudioLog.logger.error("chunk handler is behind; a chunk was not handed over")
            return false
        }
        return true
    }

    func finishStretches() {
        let generation = waiting.withLock { $0.generation }
        continuation.yield(Entry(work: .finishStretches, generation: generation))
    }

    @discardableResult
    func discardWaiting() -> [AudioSegment] {
        waiting.withLock { state in
            state.generation += 1
            defer { state.clips = [:] }
            return Array(state.clips.values)
        }
    }

    func dropWaiting(_ speech: PausedSpeech) async -> [AudioSegment] {
        let skipped = handler.takeAllButKept(discardWaiting().filter(speech.includes))
        await waitForHandOver()
        let fromHandler = await handler.discardWaiting(speech)
        let known = Set(fromHandler.compactMap(\.identity))
        return fromHandler + skipped.filter { $0.identity.map(known.contains) != true }
    }

    private func waitForHandOver() async {
        await withCheckedContinuation { reply in
            let busy = waiting.withLock { state in
                if state.handingOver { state.handOverWaiters.append(reply) }
                return state.handingOver
            }
            if !busy { reply.resume() }
        }
    }

    func finish() {
        continuation.finish()
    }

    func waitUntilDone() async {
        await worker.value
    }

    func waitUntilDone(atMost seconds: TimeInterval) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !done.withLock({ $0 }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}

enum AudioLog {
    static let logger = Logger(subsystem: "io.github.harsha0912.recall", category: "audio")
}
