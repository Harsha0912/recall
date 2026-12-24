import enum FluidAudio.DownloadError
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing
import os

@testable import RecallAudio

private let start = Date(timeIntervalSince1970: 9_000)

private actor OfflineEngine: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private var failure: any Error
    private var online = false
    private(set) var calls = 0

    init(failure: any Error = TranscriptionError.modelUnreachable(model: "test", reason: "offline"))
    {
        self.failure = failure
    }

    func prepare() async throws {}

    func goOnline() { online = true }

    func fail(with error: any Error) { failure = error }

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        calls += 1
        guard online else { throw failure }
        return [TranscriptSegment(start: 0, end: 1, text: "purple harbor")]
    }
}

private func pipeline(
    _ engine: OfflineEngine,
    _ database: RecallDatabase,
    retry: Duration = .milliseconds(20)
) -> TranscriptionPipeline {
    TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio(),
        modelRetry: retry,
        now: { Date() + 3_600 }
    )
}

private func hear(_ pipeline: TranscriptionPipeline, _ segment: AudioSegment) async throws {
    try await pipeline.handle(
        AudioChunk(
            stream: segment.stream,
            startedAt: segment.startedAt,
            samples: loudSecond,
            audioSegment: segment
        )
    )
}

private let triedAgain: [TranscriptionError] = [
    .modelUnreachable(model: "test", reason: "offline"),
    .modelNotLoaded(model: "test", reason: "short of memory"),
]

@Test(.timeLimit(.minutes(20)), arguments: [AudioStream.mic, .system], triedAgain)
func speechHeardBeforeTheModelLoadsIsTranscribedWithoutMoreSpeech(
    _ stream: AudioStream,
    failure: TranscriptionError
) async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, stream: stream, startedAt: start)
    let engine = OfflineEngine(failure: failure)
    let pipeline = pipeline(engine, database)

    pipeline.retryModel(whileRecording: true)
    try await hear(pipeline, segment)
    await pipeline.waitUntilIdle()
    #expect(try database.transcripts.pendingAudioSegments().map(\.id) == [segment.id])
    let place = stream == .mic ? "failed" : "failed in system audio"
    #expect(
        await pipeline.statusLine().contains(" \(place), last: \(failure.localizedDescription)")
    )

    await engine.goOnline()
    try await waitUntil("one clip to be caught up") { await pipeline.counts().caughtUp == 1 }
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
    #expect(try database.transcripts.search("purple").count == 1)
    #expect(await pipeline.statusLine() == "1 chunks transcribed")
}

@Test(.timeLimit(.minutes(20)))
func aModelThatStaysUnavailableIsTriedAgainMoreThanOnce() async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, stream: .mic, startedAt: start)
    let engine = OfflineEngine()
    let pipeline = pipeline(engine, database, retry: .milliseconds(5))

    pipeline.retryModel(whileRecording: true)
    try await hear(pipeline, segment)

    try await waitUntil("six transcriptions") { await engine.calls >= 6 }
    #expect(await pipeline.counts().failed == 1)
    #expect(try database.transcripts.pendingAudioSegments().map(\.id) == [segment.id])
    #expect(try database.transcripts.count() == 0)
}

@Test(.timeLimit(.minutes(20)))
func aRetryLeavesOutSpeechThatWasDeleted() async throws {
    let database = try makeTestDatabase()
    let deleted = try insertAudioSegment(database, stream: .mic, startedAt: start)
    let kept = try insertAudioSegment(database, stream: .mic, startedAt: start + 60)
    let engine = OfflineEngine()
    let pipeline = pipeline(engine, database)
    pipeline.retryModel(whileRecording: true)

    try await hear(pipeline, deleted)
    try await waitUntil("two transcriptions") { await engine.calls >= 2 }
    _ = try database.deleteRecords(from: start, to: deleted.endedAt)
    await engine.goOnline()

    try await waitUntil("one clip to be caught up") { await pipeline.counts().caughtUp == 1 }
    await pipeline.waitUntilIdle()
    let saved = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.audioSegmentID) == [kept.id])
}

@Test(
    .timeLimit(.minutes(20)),
    arguments: [
        EngineFailed(), TranscriptionError.modelUnavailable(model: "test", reason: "cannot run"),
    ] as [any Error]
)
func otherFailuresAreNotRetriedOnATimer(_ failure: any Error) async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, stream: .mic, startedAt: start)
    let engine = OfflineEngine(failure: failure)
    let pipeline = pipeline(engine, database, retry: .milliseconds(5))

    pipeline.retryModel(whileRecording: true)
    try await hear(pipeline, segment)
    await pipeline.waitUntilIdle()
    let before = await engine.calls
    try await Task.sleep(for: .milliseconds(200))

    #expect(await engine.calls == before)
}

private let cannotRun = TranscriptionError.modelUnavailable(model: "test", reason: "cannot run")

@Test(.timeLimit(.minutes(20)), arguments: [AudioStream.mic, .system])
func speechThatLoadsTheModelBringsBackWaitingClipsFromEitherStream(
    _ waiting: AudioStream
) async throws {
    let database = try makeTestDatabase()
    let first = try insertAudioSegment(database, stream: waiting, startedAt: start)
    let engine = OfflineEngine(failure: cannotRun)
    let pipeline = pipeline(engine, database)
    pipeline.retryModel(whileRecording: true)
    try await hear(pipeline, first)
    await pipeline.waitUntilIdle()

    await engine.goOnline()
    let second = try insertAudioSegment(database, stream: .mic, startedAt: start + 60)
    try await hear(pipeline, second)

    try await waitUntil("one clip to be caught up") { await pipeline.counts().caughtUp == 1 }
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
}

@Test(
    .timeLimit(.minutes(20)),
    arguments: [AudioStream.mic, .system],
    [false, true]
)
func aModelThatCannotRunEndsTheTimerForBothStreams(
    _ waiting: AudioStream,
    recordingRestarts: Bool
) async throws {
    for wait in [2.0, 10, 50, 250] {
        let began = ContinuousClock.now
        let database = try makeTestDatabase()
        let first = try insertAudioSegment(database, stream: waiting, startedAt: start)
        let engine = OfflineEngine()
        let pipeline = pipeline(engine, database, retry: .seconds(wait))
        pipeline.retryModel(whileRecording: true)
        defer { pipeline.retryModel(whileRecording: false) }
        try await hear(pipeline, first)
        await pipeline.waitUntilIdle()

        await engine.fail(with: cannotRun)
        let second = try insertAudioSegment(database, stream: .mic, startedAt: start + 60)
        try await hear(pipeline, second)
        await pipeline.waitUntilIdle()
        if recordingRestarts {
            pipeline.retryModel(whileRecording: false)
            pipeline.retryModel(whileRecording: true)
        }
        let before = await engine.calls
        guard ContinuousClock.now - began < .seconds(wait) else { continue }
        try await Task.sleep(for: .seconds(wait + 1))

        #expect(await engine.calls == before)
        return
    }
    Issue.record("This Mac was too busy to check the timer")
}

private enum Ending: CaseIterable {
    case pause, away, sleep, stop

    func end(_ recorder: AudioRecorder) async {
        switch self {
        case .pause: await recorder.apply(RecordingState(paused: true))
        case .away:
            var away = RecordingState()
            away.isAway = true
            await recorder.apply(away)
        case .sleep: await recorder.setAsleep(true, start: 1)
        case .stop: await recorder.stop()
        }
    }

    func resume(_ recorder: AudioRecorder) async throws {
        switch self {
        case .pause, .away: await recorder.apply(RecordingState())
        case .sleep: await recorder.setAsleep(false, start: 1)
        case .stop: try await recorder.start()
        }
    }
}

private func recorder(
    _ context: CaptureContext,
    _ pipeline: TranscriptionPipeline,
    _ mic: FakeAudioInput
) -> AudioRecorder {
    AudioRecorder(
        context: context,
        chunkHandler: pipeline,
        inputs: [.mic: mic],
        options: AudioRecorderOptions(streams: [.mic]),
        timing: .fast,
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false
    )
}

private func expectNoMoreCalls(_ engine: OfflineEngine) async throws {
    let ended = await engine.calls
    try await waitUntil("three quiet seconds") {
        let before = await engine.calls
        for _ in 0..<3 {
            try await Task.sleep(for: .seconds(1))
            guard await engine.calls == before else { return false }
        }
        return true
    }
    #expect(await engine.calls <= ended + 5)
}

@Test(.timeLimit(.minutes(20)), arguments: Ending.allCases)
private func retriesEndWithRecordingAndReturnWithIt(_ ending: Ending) async throws {
    let context = try makeTestContext()
    let engine = OfflineEngine()
    let pipeline = pipeline(engine, context.database, retry: .milliseconds(50))
    let mic = FakeAudioInput()
    let recorder = recorder(context, pipeline, mic)
    try await recorder.start()
    mic.push(TestAudio.syllables(seconds: 61), startingAt: Date() - 61)
    try await waitUntil("eight transcriptions") { await engine.calls >= 8 }

    await ending.end(recorder)
    try await expectNoMoreCalls(engine)

    let stopped = await engine.calls
    try await ending.resume(recorder)
    try await waitUntil("a transcription after the stop") { await engine.calls > stopped }
    await recorder.stop()
}

@Test(.timeLimit(.minutes(20)))
func aClipSavedAfterTheScreenLocksDoesNotStartRetries() async throws {
    let context = try makeTestContext()
    let engine = OfflineEngine()
    let pipeline = pipeline(engine, context.database, retry: .milliseconds(50))
    let mic = FakeAudioInput(holdingStops: true)
    let recorder = recorder(context, pipeline, mic)
    let clips = { @Sendable in
        (try? context.database.audioSegments.segments(from: .distantPast, to: .distantFuture).count)
            ?? 0
    }
    try await recorder.start()
    mic.push(TestAudio.syllables(seconds: 5), startingAt: Date() - 5)
    try await waitUntil("the recorder to hold sound") { await recorder.isHoldingAudio() }
    mic.interrupt()
    try await waitUntil("the microphone's stop to be held") { mic.isHoldingStop }
    #expect(clips() == 0)
    let locking = Task { await Ending.away.end(recorder) }
    try await waitUntil("the microphone to be closing") {
        let line = await recorder.statusLine()
        return line.contains("still closing") || line.contains("not answering")
    }

    mic.releaseStop()
    await locking.value
    try await waitUntil("one saved clip") { clips() == 1 }
    try await waitUntil("a first transcription") { await engine.calls >= 1 }
    try await expectNoMoreCalls(engine)
    await recorder.stop()
}

@Test(.timeLimit(.minutes(20)))
func lockingEndsRetriesBeforeTheMicrophoneHasStopped() async throws {
    let context = try makeTestContext()
    let engine = OfflineEngine()
    let pipeline = pipeline(engine, context.database, retry: .milliseconds(50))
    let mic = FakeAudioInput(holdingStops: true)
    let recorder = recorder(context, pipeline, mic)
    try await recorder.start()
    mic.push(TestAudio.syllables(seconds: 61), startingAt: Date() - 61)
    try await waitUntil("eight transcriptions") { await engine.calls >= 8 }

    let locking = Task { await Ending.away.end(recorder) }
    try await waitUntil("the microphone's stop to be held") { mic.isHoldingStop }
    try await expectNoMoreCalls(engine)

    mic.releaseStop()
    await locking.value
    await recorder.stop()
}

@Test(.timeLimit(.minutes(20)), arguments: [false, true])
func aQuickResumeStartsRetriesAgain(pauseArrivesLate: Bool) async throws {
    let context = try makeTestContext()
    let engine = OfflineEngine()
    let pipeline = pipeline(engine, context.database, retry: .milliseconds(50))
    let mic = FakeAudioInput(holdingStops: true)
    let recorder = recorder(context, pipeline, mic)
    let recording = RecordingState()
    await recorder.apply(recording, order: 1)
    try await recorder.start()
    mic.push(TestAudio.syllables(seconds: 61), startingAt: Date() - 61)
    try await waitUntil("eight transcriptions") { await engine.calls >= 8 }

    if pauseArrivesLate { await recorder.apply(recording, order: 3) }
    let pausing = Task { await recorder.apply(RecordingState(paused: true), order: 2) }
    try await waitUntil("the microphone's stop to be held") { mic.isHoldingStop }
    try await expectNoMoreCalls(engine)
    let paused = await engine.calls
    let resuming = Task { await recorder.apply(recording, order: 4) }
    try await waitUntil("a transcription after the pause") { await engine.calls > paused }
    mic.releaseStop()
    await pausing.value
    await resuming.value

    let resumed = await engine.calls
    try await waitUntil("three transcriptions after the resume") {
        await engine.calls > resumed + 2
    }
    try await waitUntil("the microphone to run") { mic.isRunning }
    await recorder.stop()
}

@Test(.timeLimit(.minutes(20)))
func aModelThatLoadsAfterRecordingEndsWaitsForItToResume() async throws {
    let tries = OSAllocatedUnfairLock(initialState: 0)
    let retry = ModelRetry(first: .milliseconds(5))
    retry.onReady { tries.withLock { $0 += 1 } }
    retry.setRecording(true)
    retry.modelUnavailable()
    retry.setRecording(false)
    retry.modelLoaded()
    try await Task.sleep(for: .milliseconds(100))
    #expect(tries.withLock { $0 } == 0)

    retry.setRecording(true)
    try await waitUntil("the first try") { tries.withLock { $0 } == 1 }
}

@Test func theSpeechEngineTellsNetworkFailuresApart() {
    let offline = URLError(.notConnectedToInternet)
    #expect(
        ModelHolder<Int>.downloadFailure(offline, model: "test")
            == .modelUnreachable(model: "test", reason: offline.localizedDescription)
    )
    let full = CocoaError(.fileWriteOutOfSpace)
    #expect(
        ModelHolder<Int>.downloadFailure(full, model: "test")
            == .modelUnavailable(model: "test", reason: full.localizedDescription)
    )
}

@Test func onlyNetworkFailuresCountAsUnreachable() {
    let server = NSError(domain: "HTTP", code: 503)
    let missing = NSError(domain: "HTTP", code: 404)
    #expect(ModelNetworkFailure.matches(URLError(.notConnectedToInternet)))
    #expect(ModelNetworkFailure.matches(URLError(.timedOut)))
    #expect(ModelNetworkFailure.matches(DownloadError.stalled(path: "a", window: 30)))
    #expect(
        ModelNetworkFailure.matches(DownloadError.downloadFailed(path: "a", underlying: server))
    )
    #expect(
        !ModelNetworkFailure.matches(DownloadError.downloadFailed(path: "a", underlying: missing))
    )
    #expect(!ModelNetworkFailure.matches(URLError(.cancelled)))
    #expect(!ModelNetworkFailure.matches(DownloadError.invalidArtifact(path: "a", reason: "size")))
    #expect(!ModelNetworkFailure.matches(CocoaError(.fileWriteOutOfSpace)))
    #expect(!ModelNetworkFailure.matches(EngineFailed()))
}
