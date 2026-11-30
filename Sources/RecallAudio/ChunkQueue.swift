import Foundation
import os

/// Hands saved chunks to the `AudioChunkHandler` one at a time, on its own
/// task, so a slow transcription model never holds up recording.
///
/// Both streams share one queue, so chunks reach the handler in the order
/// they were saved. If the handler falls far behind (more than `capacity`
/// chunks, about 20 minutes of speech), new chunks are not handed over. Their
/// audio is still saved, so nothing is lost from the recording itself.
final class ChunkQueue: Sendable {
    static let capacity = 40

    /// One piece of work for the handler, with the discard count at the
    /// time it was queued.
    private struct Entry: Sendable {
        enum Work: Sendable {
            case chunk(AudioChunk)
            case finishStretches
            /// Pause: the handler drops what waits, and the IDs go back.
            case dropWaiting(CheckedContinuation<[Int64], Never>)
        }
        var work: Work
        var generation: Int
    }

    /// The discard count, and the audio segments queued but not yet handed
    /// over, kept under one lock so a discard sees them exactly.
    private struct Waiting {
        var generation = 0
        var segmentIDs: Set<Int64> = []
    }

    private let continuation: AsyncStream<Entry>.Continuation
    private let worker: Task<Void, Never>
    private let handler: any AudioChunkHandler
    /// Goes up on each discard. Chunks queued before are skipped.
    private let waiting = OSAllocatedUnfairLock(initialState: Waiting())
    /// True once the handler has had everything and `finish()` was called.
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

    /// Queues one chunk. Returns false when the queue is full.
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

    /// Asks the handler to finish its open stretches once it has had every
    /// chunk queued before this call.
    func finishStretches() {
        let generation = waiting.withLock { $0.generation }
        continuation.yield(Entry(work: .finishStretches, generation: generation))
    }

    /// Skips every chunk queued so far. The chunk the handler is working on
    /// right now still finishes. Returns the audio segment IDs it skipped.
    @discardableResult
    func discardWaiting() -> [Int64] {
        waiting.withLock { state in
            state.generation += 1
            defer { state.segmentIDs = [] }
            return state.segmentIDs.sorted()
        }
    }

    /// For pause: skips every chunk queued so far, then asks the handler, in
    /// turn after the chunk it may be taking right now, to drop what waits
    /// with it. Returns the audio segment IDs of everything dropped, so the
    /// caller can delete those clips.
    func dropWaiting() async -> [Int64] {
        let skipped = discardWaiting()
        let generation = waiting.withLock { $0.generation }
        let fromHandler = await withCheckedContinuation { reply in
            let entry = Entry(work: .dropWaiting(reply), generation: generation)
            if case .enqueued = continuation.yield(entry) { return }
            // Full or finished: ask the handler directly instead.
            Task { [handler] in reply.resume(returning: await handler.discardWaiting()) }
        }
        return Array(Set(skipped).union(fromHandler)).sorted()
    }

    /// No more chunks will come. The handler still gets the queued ones.
    func finish() {
        continuation.finish()
    }

    /// Waits until the handler has had every queued chunk. Call `finish()` first.
    func waitUntilDone() async {
        await worker.value
    }

    /// Like `waitUntilDone()`, but gives up after `seconds`. Quitting uses
    /// it, so a long transcription queue cannot hold the app open. Audio
    /// that was not transcribed stays saved and is picked up next launch.
    func waitUntilDone(atMost seconds: TimeInterval) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !done.withLock({ $0 }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}

/// Where audio capture writes its log lines (Console.app, subsystem
/// io.github.harsha0912.recall). Never log samples or transcripts.
enum AudioLog {
    static let logger = Logger(subsystem: "io.github.harsha0912.recall", category: "audio")
}
