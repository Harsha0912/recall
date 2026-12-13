import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

@Test func pauseDropsTheChunksWaitingForTranscription() async throws {
    try await checkBufferedClips(signInCancelled: nil)
}

@Test(arguments: [false, true])
func driveSignInKeepsQueuedAndOpenAudio(cancelled: Bool) async throws {
    try await checkBufferedClips(signInCancelled: cancelled)
}

private func checkBufferedClips(signInCancelled: Bool?) async throws {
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

    mic.push(TestAudio.syllables(seconds: 65), startingAt: Date() - 65)
    #expect(await eventually { await engine.waitingCount == 1 })
    #expect(
        await eventually {
            (try? audio.segments(from: .distantPast, to: .distantFuture).count) == 2
        }
    )

    let expected = signInCancelled == nil ? 1 : 3
    if let signInCancelled {
        var state = RecordingState()
        state.holdForDriveSignIn()
        await recorder.apply(state)
        #expect(!mic.isRunning)
        #expect(try audio.segments(from: .distantPast, to: .distantFuture).count == 3)
        if signInCancelled {
            let data = try JSONEncoder().encode(state)
            await recorder.apply(try JSONDecoder().decode(RecordingState.self, from: data))
        } else {
            state.paused = false
            await recorder.apply(state)
        }
        #expect(mic.isRunning == !signInCancelled)
    } else {
        await recorder.apply(RecordingState(paused: true))
    }
    await engine.openGate()
    await recorder.stop()
    await recorder.waitForChunkHandler()
    await pipeline.waitUntilIdle()

    let kept = try audio.segments(from: .distantPast, to: .distantFuture)
    #expect(kept.count == expected)
    #expect(try context.database.transcripts.count() == expected)
    let pending = try context.database.transcripts.pendingAudioSegments(
        stream: .mic,
        excluding: [],
        limit: 10
    )
    #expect(pending.isEmpty)
    let clips = FileManager.default.enumerator(atPath: context.dataDirectory.path)?
        .compactMap { $0 as? String }
        .filter { $0.hasSuffix(".m4a.enc") }
    #expect(clips?.count == expected)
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

@Test func pauseDoesNotWaitForAStretchThatIsStillFinishing() async {
    let handler = StuckStretchHandler()
    let queue = ChunkQueue(handler: handler)
    queue.finishStretches()

    let answered = await withTaskGroup(of: Bool.self) { group in
        group.addTask {
            _ = await queue.dropWaiting()
            return true
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(5))
            return false
        }
        let first = await group.next() ?? false
        handler.release()
        group.cancelAll()
        return first
    }

    #expect(answered)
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

    func discardWaiting() async -> [Int64] {
        await pipeline.discardWaiting()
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
    let id = try #require(segment.id)
    let handler = SlowHandOver(pipeline: pipeline)
    let queue = ChunkQueue(handler: handler)
    queue.send(
        AudioChunk(stream: .mic, startedAt: Date() - 2, samples: loudSecond, audioSegmentID: id)
    )
    #expect(await eventually { handler.hasEntered })

    let dropped = await queue.dropWaiting()
    for each in dropped {
        _ = try context.database.audioSegments.delete(id: each)
    }
    #expect(await eventually { await engine.waitingCount > 0 || dropped.contains(id) })
    await engine.openGate()
    queue.finish()
    await queue.waitUntilDone()
    await pipeline.waitUntilIdle()

    let transcribed = await engine.calls > 0
    #expect(transcribed != dropped.contains(id))
    #expect(await pipeline.counts().failed == 0)
}
