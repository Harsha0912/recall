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

    /// A chunk, or a request to finish the open stretches (`chunk` nil),
    /// with the discard count at the time it was queued.
    private struct Entry: Sendable {
        var chunk: AudioChunk?
        var generation: Int
    }

    private let continuation: AsyncStream<Entry>.Continuation
    private let worker: Task<Void, Never>
    /// Goes up on each `discardWaiting()`. Chunks queued before are skipped.
    private let generation = OSAllocatedUnfairLock(initialState: 0)
    /// True once the handler has had everything and `finish()` was called.
    private let done = OSAllocatedUnfairLock(initialState: false)

    init(handler: any AudioChunkHandler) {
        let (entries, continuation) = AsyncStream.makeStream(
            of: Entry.self,
            bufferingPolicy: .bufferingOldest(Self.capacity)
        )
        self.continuation = continuation
        let generation = self.generation
        let done = self.done
        worker = Task {
            defer { done.withLock { $0 = true } }
            for await entry in entries {
                guard entry.generation == generation.withLock({ $0 }) else { continue }
                guard let chunk = entry.chunk else {
                    await handler.finishStretches()
                    continue
                }
                do {
                    try await handler.handle(chunk)
                } catch {
                    AudioLog.logger.error(
                        "chunk handler failed: \(String(describing: error), privacy: .public)"
                    )
                }
            }
        }
    }

    /// Queues one chunk. Returns false when the queue is full.
    @discardableResult
    func send(_ chunk: AudioChunk) -> Bool {
        let entry = Entry(chunk: chunk, generation: generation.withLock { $0 })
        if case .dropped = continuation.yield(entry) {
            AudioLog.logger.error("chunk handler is behind; a chunk was not handed over")
            return false
        }
        return true
    }

    /// Asks the handler to finish its open stretches once it has had every
    /// chunk queued before this call.
    func finishStretches() {
        continuation.yield(Entry(chunk: nil, generation: generation.withLock { $0 }))
    }

    /// Skips every chunk queued so far. The chunk the handler is working on
    /// right now still finishes.
    func discardWaiting() {
        generation.withLock { $0 += 1 }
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
