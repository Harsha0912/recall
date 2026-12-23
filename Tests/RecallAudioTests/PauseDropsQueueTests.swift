import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing
import os

@testable import RecallAudio

@Test func pauseDropsTheChunksWaitingForTranscription() async throws {
    let context = try makeTestContext()
    let engine = GatedEngine()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: context.database,
        storedAudio: FakeStoredAudio()
    )
    let mic = FakeAudioInput()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: pipeline,
        inputs: [.mic: mic],
        options: AudioRecorderOptions(streams: [.mic]),
        timing: .fast,
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false
    )
    let audio = context.database.audioSegments
    try await recorder.start()

    mic.push(TestAudio.syllables(seconds: 61), startingAt: Date() - 61)
    try await waitUntil("one clip in the transcriber") { await engine.waitingCount == 1 }
    try await waitUntil("two saved clips") {
        (try? audio.segments(from: .distantPast, to: .distantFuture).count) == 2
    }

    #expect(recorder.lastSavedMicrophoneEnd != nil)
    await recorder.apply(RecordingState(paused: true))
    #expect(recorder.lastSavedMicrophoneEnd == nil)
    await engine.openGate()
    await recorder.stop()
    await recorder.waitForChunkHandler()
    await pipeline.waitUntilIdle()

    let kept = try audio.segments(from: .distantPast, to: .distantFuture)
    #expect(kept.count == 1)
    #expect(try context.database.transcripts.count() == 1)
    let pending = try context.database.transcripts.pendingAudioSegments(
        stream: .mic,
        excluding: [],
        limit: 10
    )
    #expect(pending.isEmpty)
    let clips = FileManager.default.enumerator(atPath: context.dataDirectory.path)?
        .compactMap { $0 as? String }
        .filter { $0.hasSuffix(".m4a.enc") }
    #expect(clips?.count == 1)
}

private final class StuckStretchHandler: AudioChunkHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var released = false

    func release() {
        lock.withLock { released = true }
    }

    func handle(_ chunk: AudioChunk) async throws {}

    func finishStretches() async {
        while !lock.withLock({ released }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

@Test func pauseDoesNotWaitForAStretchThatIsStillFinishing() async throws {
    let handler = StuckStretchHandler()
    defer { handler.release() }
    let queue = ChunkQueue(handler: handler)
    queue.finishStretches()

    let isAnswered = OSAllocatedUnfairLock(initialState: false)
    Task {
        _ = await queue.dropWaiting(PausedSpeech(pausedAt: Date()))
        isAnswered.withLock { $0 = true }
    }
    try await waitUntil("the pause to be answered") { isAnswered.withLock { $0 } }

    handler.release()
    queue.finish()
    await queue.waitUntilDone()
}

private final class SlowHandOver: AudioChunkHandler, @unchecked Sendable {
    let pipeline: TranscriptionPipeline
    private let lock = NSLock()
    private var entered = false

    init(pipeline: TranscriptionPipeline) {
        self.pipeline = pipeline
    }

    var hasEntered: Bool { lock.withLock { entered } }

    func handle(_ chunk: AudioChunk) async throws {
        lock.withLock { entered = true }
        try? await Task.sleep(for: .milliseconds(200))
        try await pipeline.handle(chunk)
    }

    func discardWaiting(_ speech: PausedSpeech) async -> [AudioSegment] {
        await pipeline.discardWaiting(speech)
    }
}

@Test func aChunkPauseDropsWhileItIsHandedOverIsNeverTranscribed() async throws {
    let context = try makeTestContext()
    let engine = GatedEngine()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: context.database,
        storedAudio: nil
    )
    let segment = try context.database.audioSegments.insert(
        AudioSegment(
            stream: .mic,
            file: "clip.m4a.enc",
            startedAt: Date() - 2,
            endedAt: Date() - 1,
            bytes: 1
        )
    )
    let identity = try #require(segment.identity)
    let handler = SlowHandOver(pipeline: pipeline)
    let queue = ChunkQueue(handler: handler)
    queue.send(
        AudioChunk(stream: .mic, startedAt: Date() - 2, samples: loudSecond, audioSegment: segment)
    )
    try await waitUntil("the handler to begin") { handler.hasEntered }

    let dropped = Set(
        await queue.dropWaiting(PausedSpeech(pausedAt: Date())).compactMap(\.identity)
    )
    for each in dropped {
        _ = try context.database.audioSegments.delete(id: each.id)
    }
    try await waitUntil("the clip to be transcribed or dropped") {
        await engine.waitingCount > 0 || dropped.contains(identity)
    }
    await engine.openGate()
    queue.finish()
    await queue.waitUntilDone()
    await pipeline.waitUntilIdle()

    let transcribed = await engine.calls > 0
    #expect(transcribed != dropped.contains(identity))
    #expect(await pipeline.counts().failed == 0)
}
