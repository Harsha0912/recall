import Foundation
import os

final class ChunkQueue: Sendable {
    static let capacity = 40

    private struct Entry: Sendable {
        enum Work: Sendable {
            case chunk(AudioChunk)
            case finishStretches
            case dropWaiting(CheckedContinuation<[Int64], Never>)
        }
        var work: Work
        var generation: Int
    }

    private struct Waiting {
        var generation = 0
        var segmentIDs: Set<Int64> = []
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
        let current = waiting.withLock { state in
            if case .chunk(let chunk) = entry.work, let id = chunk.audioSegmentID {
                state.segmentIDs.remove(id)
            }
            return state.generation
        }
        switch entry.work {
        case .dropWaiting(let reply):
            reply.resume(returning: await handler.discardWaiting())
        case .finishStretches:
            guard entry.generation == current else { return }
            await handler.finishStretches()
        case .chunk(let chunk):
            guard entry.generation == current else { return }
            do {
                try await handler.handle(chunk)
            } catch {
                AudioLog.logger.error(
                    "chunk handler failed: \(String(describing: error), privacy: .public)"
                )
            }
        }
    }

    @discardableResult
    func send(_ chunk: AudioChunk) -> Bool {
        let generation = waiting.withLock { state in
            if let id = chunk.audioSegmentID { state.segmentIDs.insert(id) }
            return state.generation
        }
        if case .dropped = continuation.yield(Entry(work: .chunk(chunk), generation: generation)) {
            if let id = chunk.audioSegmentID {
                waiting.withLock { _ = $0.segmentIDs.remove(id) }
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
    func discardWaiting() -> [Int64] {
        waiting.withLock { state in
            state.generation += 1
            defer { state.segmentIDs = [] }
            return state.segmentIDs.sorted()
        }
    }

    func dropWaiting() async -> [Int64] {
        let skipped = discardWaiting()
        let generation = waiting.withLock { $0.generation }
        let fromHandler = await withCheckedContinuation { reply in
            let entry = Entry(work: .dropWaiting(reply), generation: generation)
            if case .enqueued = continuation.yield(entry) { return }
            Task { [handler] in reply.resume(returning: await handler.discardWaiting()) }
        }
        return Array(Set(skipped).union(fromHandler)).sorted()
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
