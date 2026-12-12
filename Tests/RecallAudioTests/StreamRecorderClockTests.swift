import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private struct MicRig {
    let context: CaptureContext
    let mic: FakeAudioInput
    let recorder: AudioRecorder

    init(
        timing: RetryTiming = .fast,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) throws {
        context = try makeTestContext()
        mic = FakeAudioInput()
        recorder = AudioRecorder(
            context: context,
            chunkHandler: CollectingHandler(),
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: timing,
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            now: now
        )
    }

    var segments: [AudioSegment] {
        (try? context.database.audioSegments.segments(from: .distantPast, to: .distantFuture))
            ?? []
    }
}

private final class SteadyClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = ContinuousClock.now

    var now: ContinuousClock.Instant { lock.withLock { current } }

    func advance(_ duration: Duration) {
        lock.withLock { current += duration }
    }
}

@Test func aWallClockSetBackAfterADeleteDoesNotDiscardNewAudio() async throws {
    let rig = try MicRig()
    try await rig.recorder.start()
    rig.mic.push(TestAudio.syllables(seconds: 3), startingAt: Date() - 3)
    await rig.recorder.discardBuffered()

    rig.mic.push(
        TestAudio.syllables(seconds: 4),
        startingAt: Date().addingTimeInterval(-3_600),
        heardAt: .now
    )
    await rig.recorder.stop()

    let segment = try #require(rig.segments.first)
    #expect(rig.segments.count == 1)
    #expect(abs(segment.endedAt.timeIntervalSince(segment.startedAt) - 4) < 0.1)
}

@Test func audioHeardBeforeADeleteIsDroppedEvenIfItsWallTimeIsLater() async throws {
    let rig = try MicRig()
    try await rig.recorder.start()
    let heardBefore = ContinuousClock.now - .seconds(5)
    await rig.recorder.discardBuffered()

    rig.mic.push(
        TestAudio.syllables(seconds: 4),
        startingAt: Date().addingTimeInterval(3_600),
        heardAt: heardBefore
    )
    await rig.recorder.stop()

    #expect(rig.segments.isEmpty)
}

@Test func failuresAreForgottenAfterThirtySecondsOfSteadyRecording() async throws {
    let clock = SteadyClock()
    let rig = try MicRig(
        timing: RetryTiming(afterInterruption: 0.05, afterFailure: 600, longest: 600),
        now: { clock.now }
    )
    try await rig.recorder.start()
    rig.mic.interrupt()
    #expect(await eventually(within: 10) { rig.mic.startCount == 2 && rig.mic.isRunning })
    #expect(
        await eventually(within: 10) { await rig.recorder.statusLine().hasPrefix("mic recording") }
    )

    clock.advance(.seconds(31))
    rig.mic.push(TestAudio.syllables(seconds: 1), startingAt: Date(), heardAt: clock.now)
    rig.mic.interrupt()

    #expect(await eventually(within: 10) { rig.mic.startCount == 3 && rig.mic.isRunning })
    await rig.recorder.stop()
}
