import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing
import os

@testable import RecallAudio

private enum RetryScope {
    @TaskLocal static var token: RetryToken?
}

private final class RetryToken: Sendable {
    let done: OSAllocatedUnfairLock<Bool>

    init(_ done: OSAllocatedUnfairLock<Bool>) {
        self.done = done
    }

    deinit {
        done.withLock { $0 = true }
    }
}

private final class RetryHolds: Sendable {
    private struct State {
        var delays: [TimeInterval] = []
        var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
        var finished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var delays: [TimeInterval] { state.withLock { $0.delays } }

    func hold(_ delay: TimeInterval) async {
        await withCheckedContinuation { continuation in
            let ready = state.withLock {
                if $0.finished { return true }
                $0.delays.append(delay)
                $0.waiting[$0.delays.count] = continuation
                return false
            }
            if ready { continuation.resume() }
        }
    }

    func release(_ id: Int) {
        state.withLock { $0.waiting.removeValue(forKey: id) }?.resume()
    }

    func finish() {
        let held = state.withLock {
            $0.finished = true
            let held = Array($0.waiting.values)
            $0.waiting.removeAll()
            return held
        }
        for one in held { one.resume() }
    }
}

@Suite(.timeLimit(.minutes(10))) struct CancelledRetryTests {
    @Test(arguments: [AudioStream.mic, .system])
    func cancelledRetryCannotDisplaceANewerDelay(stream: AudioStream) async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let input = FakeAudioInput(failingStarts: 2)
        let queue = ChunkQueue(handler: CollectingHandler())
        defer { queue.finish() }
        let waits = RetryHolds()
        defer { waits.finish() }
        let recorder = StreamRecorder(
            input: input,
            saver: AudioSegmentSaver(
                database: context.database,
                mediaFiles: context.mediaFiles,
                workFolder: context.dataDirectory.appendingPathComponent("work")
            ),
            chunker: AudioChunker(stream: stream),
            timing: RetryTiming(wait: { await waits.hold($0) }),
            previews: PreviewAudioGate(),
            isAway: { false }
        )
        let done = OSAllocatedUnfairLock(initialState: false)
        await RetryScope.$token.withValue(RetryToken(done)) {
            await recorder.turnOn(sendingTo: queue)
        }
        try await waitUntil("the first wait") { waits.delays == [5] }
        let entry = RetryHolds()
        defer { entry.finish() }
        let late = Task {
            await entry.hold(5)
            guard !Task.isCancelled else { return }
            await entry.hold(0)
            await recorder.retryAfterWait()
        }
        try await waitUntil("the first retry") { entry.delays == [5] }
        entry.release(1)
        try await waitUntil("the second retry") { entry.delays == [5, 0] }
        await recorder.turnOff(keepingOpenChunk: false)
        await recorder.turnOn(sendingTo: queue)
        try await waitUntil("the second wait") { waits.delays == [5, 10] }
        #expect(!done.withLock { $0 })
        late.cancel()
        entry.release(2)
        await late.value
        #expect(!input.isRunning)
        #expect(input.startCount == 2)
        await recorder.turnOn(sendingTo: queue)
        #expect(input.startCount == 2)
        waits.release(1)
        try await waitUntil("the input to run or the start to end") {
            input.isRunning || done.withLock { $0 }
        }
        #expect(!input.isRunning, "Cancelled retry reopened capture early")
        #expect(input.startCount == 2)
        await recorder.turnOn(sendingTo: queue)
        #expect(input.startCount == 2)
        #expect(waits.delays == [5, 10])
        waits.release(2)
        try await waitUntil("the input to run") { input.isRunning }
        #expect(input.startCount == 3)
        #expect(await recorder.phase == .recording)
        await recorder.turnOff(keepingOpenChunk: false)
        #expect(!input.isRunning)
        queue.finish()
        await queue.waitUntilDone()
    }
}
