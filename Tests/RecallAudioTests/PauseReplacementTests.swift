import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallAudio

@Test func pausingKeepsTranscribedAudioReusingADeletedDeferredID() async throws {
    let context = try makeTestContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let db = context.database
    let files = try context.mediaFiles.store()
    let engine = GatedEngine()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: db,
        storedAudio: EncryptedAudioReader(mediaFiles: context.mediaFiles),
        queueCapacity: 1
    )
    let input = FakeAudioInput(heard: { _ in .now })
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: pipeline,
        inputs: [.system: input],
        options: AudioRecorderOptions(streams: [.system], keepsSilence: true),
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false
    )
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let samples = TestAudio.tone(seconds: 20.01)
    @Sendable func transcript() throws -> [TranscriptRecord] {
        try db.transcripts.segments(from: start + 120, to: start + 160)
    }
    func latest() throws -> AudioSegment {
        try #require(try db.audioSegments.segments(from: start, to: start + 160).last)
    }
    do {
        await recorder.apply(RecordingState(callMode: true))
        try await recorder.start()
        try await waitUntil("the input to run") { input.isRunning }
        input.pushInOnePiece(samples, startingAt: start)
        try await waitUntil("one clip in the transcriber") { await engine.waitingCount == 1 }
        input.pushInOnePiece(samples, startingAt: start + 20.01)
        try await waitUntil("one queued clip") { await pipeline.queuedCount() == 1 }
        input.pushInOnePiece(samples, startingAt: start + 40.02)
        try await waitUntil("one clip to be put off") { await pipeline.counts().deferred == 1 }
        let old = try latest()
        await recorder.discardBuffered()
        let deleted = try db.deleteRecords(
            from: old.startedAt,
            to: old.endedAt + 1,
            discardPendingIn: files.folder
        )
        try #require(deleted.audioSegments == [old])
        try files.delete(old.file)
        await engine.openGate()
        await pipeline.waitUntilIdle()

        input.pushInOnePiece(samples, startingAt: start + 120)
        try await waitUntil("one transcript") { (try? transcript().count) == 1 }
        await pipeline.waitUntilIdle()
        let replacement = try latest()
        try #require(replacement.id == old.id && replacement.file != old.file)
        let linked = try transcript()
        try #require(linked.first?.audioSegmentID == replacement.id)
        let bytes = try files.read(replacement.file)

        await recorder.apply(RecordingState(paused: true))
        #expect(try latest() == replacement)
        #expect((try? files.read(replacement.file)) == bytes)
        #expect(try transcript() == linked)
    } catch {
        await engine.openGate()
        await recorder.stop()
        await recorder.waitForChunkHandler()
        throw error
    }
    await recorder.stop()
    await recorder.waitForChunkHandler()
}
