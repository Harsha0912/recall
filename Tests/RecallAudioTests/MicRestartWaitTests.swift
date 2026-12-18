import Foundation
import RecallCore
import Testing

@testable import RecallAudio

private final class RequestedWaits: @unchecked Sendable {
    private let lock = NSLock()
    private var delays: [TimeInterval] = []
    private var watchers: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func wait(_ delay: TimeInterval) async {
        let ready = lock.withLock {
            delays.append(delay)
            let count = delays.count
            defer { watchers.removeAll { $0.count <= count } }
            return watchers.filter { $0.count <= count }.map(\.continuation)
        }
        ready.forEach { $0.resume() }
    }

    func requested(_ count: Int) async -> [TimeInterval] {
        await withCheckedContinuation { continuation in
            let done = lock.withLock {
                if delays.count >= count { return true }
                watchers.append((count, continuation))
                return false
            }
            if done { continuation.resume() }
        }
        return lock.withLock { delays }
    }
}

private enum Run {
    case heard
    case silent
}

private func restartWaits(failingStarts: Int = 0, runs: [Run]) async throws -> [TimeInterval] {
    let waits = RequestedWaits()
    var timing = RetryTiming(afterInterruption: 1, afterFailure: 5, longest: 60)
    timing.wait = { await waits.wait($0) }
    let frozen = ContinuousClock.now
    let context = try makeTestContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let mic = FakeAudioInput(failingStarts: failingStarts)
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: CollectingHandler(),
        inputs: [.mic: mic],
        options: AudioRecorderOptions(streams: [.mic]),
        timing: timing,
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false,
        now: { frozen }
    )
    try await recorder.start()
    for (index, run) in runs.enumerated() {
        let attempt = failingStarts + index + 1
        await mic.started(times: attempt)
        if run == .heard { mic.push(TestAudio.syllables(seconds: 1), startingAt: Date()) }
        mic.interrupt()
        _ = await waits.requested(attempt)
    }
    await mic.started(times: failingStarts + runs.count + 1)
    let delays = await waits.requested(failingStarts + runs.count)
    #expect(await eventually(within: 5) { await recorder.statusLine().hasPrefix("mic recording") })
    await recorder.stop()
    return delays
}

@Suite(.timeLimit(.minutes(1))) struct MicRestartWaitTests {
    @Test func deviceChangesAfterHeardAudioRestartAfterTheShortWait() async throws {
        let waits = try await restartWaits(runs: Array(repeating: .heard, count: 5))
        #expect(waits == [1, 1, 1, 1, 1])
    }

    @Test func deviceChangesBeforeAnyAudioKeepDoublingTheWait() async throws {
        let waits = try await restartWaits(runs: Array(repeating: .silent, count: 5))
        #expect(waits == [1, 10, 20, 40, 60])
    }

    @Test func failedStartsKeepDoublingUntilAudioArrives() async throws {
        let waits = try await restartWaits(failingStarts: 3, runs: [.heard])
        #expect(waits == [5, 10, 20, 1])
    }

    @Test func failedStartsThenASilentRunKeepDoubling() async throws {
        let waits = try await restartWaits(failingStarts: 3, runs: [.silent])
        #expect(waits == [5, 10, 20, 40])
    }

    @Test func silentRunsBackOffAndTheNextHeardRunResetsTheWait() async throws {
        let waits = try await restartWaits(runs: [.heard, .silent, .silent, .heard, .heard])
        #expect(waits == [1, 10, 20, 1, 1])
    }
}
