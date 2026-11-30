import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

/// Pause drops audio that is still waiting to be transcribed: the chunk
/// queued behind a slow model is not transcribed after the pause, its saved
/// clip and row are deleted, and the catch-up cannot bring it back.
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

    // Two 30 s chunks: the model holds the first, the second waits.
    mic.push(TestAudio.syllables(seconds: 61), startingAt: Date() - 61)
    #expect(await eventually { await engine.waitingCount == 1 })
    #expect(
        await eventually {
            (try? audio.segments(from: .distantPast, to: .distantFuture).count) == 2
        }
    )

    await recorder.apply(RecordingState(paused: true))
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
