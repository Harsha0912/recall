import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallAudio

@Test func speechSavedWhileTheModelWasMissingIsTranscribedOnceItIsBack() async throws {
    let database = try makeTestDatabase()
    let available = OSAllocatedUnfairLock(initialState: false)
    let engine = ScriptedEngine { _ in
        guard available.withLock({ $0 }) else {
            throw TranscriptionError.modelUnavailable(model: "m", reason: "offline")
        }
        return [TranscriptSegment(start: 0, end: 1, text: "words")]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio()
    )
    for clip in 0..<10 {
        if clip == 5 { available.withLock { $0 = true } }
        let at = Date(timeIntervalSince1970: Double(5_000 + clip * 10))
        var chunk = AudioChunk(stream: .mic, startedAt: at, samples: loudSecond)
        chunk.audioSegment = try insertAudioSegment(database, stream: .mic, startedAt: at)
        try await pipeline.handle(chunk)
        await pipeline.waitUntilIdle()
    }
    #expect(try database.transcripts.pendingAudioSegments().count == 0)
}

@Test func oneClipThatFailsDoesNotStopTheRestFromCatchingUp() async throws {
    let database = try makeTestDatabase()
    for clip in 0..<20 {
        _ = try insertAudioSegment(
            database,
            stream: .mic,
            startedAt: Date(timeIntervalSince1970: Double(5_000 + clip * 10))
        )
    }
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let engine = ScriptedEngine { _ in
        let call = calls.withLock {
            $0 += 1
            return $0
        }
        if call == 1 { throw EngineFailed() }
        return [TranscriptSegment(start: 0, end: 1, text: "words")]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio()
    )
    await pipeline.catchUp()
    await pipeline.waitUntilIdle()
    #expect(try database.transcripts.pendingAudioSegments().count <= 1)
}

@Test func aClipThatAlwaysFailsDoesNotHoldUpTheRestEvenAfterAReopen() async throws {
    let database = try makeTestDatabase()
    for clip in 0..<6 {
        _ = try insertAudioSegment(
            database,
            stream: .mic,
            startedAt: Date(timeIntervalSince1970: Double(5_000 + clip * 10))
        )
    }
    let bad: Float = 0.123
    let engine = ScriptedEngine { samples in
        if samples.first == bad { throw EngineFailed() }
        return [TranscriptSegment(start: 0, end: 1, text: "words")]
    }
    for _ in 0..<3 {
        let pipeline = TranscriptionPipeline(
            engine: engine,
            makeDiarizer: { _ in nil },
            database: database,
            storedAudio: OneBadClip(bad: Date(timeIntervalSince1970: 5_000), marker: bad)
        )
        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
    }
    #expect(try database.transcripts.pendingAudioSegments().count == 1)
}

private struct OneBadClip: StoredAudioReader {
    let bad: Date
    let marker: Float

    func samples(of segment: AudioSegment) throws -> [Float] {
        segment.startedAt == bad ? [marker] + loudSecond : loudSecond
    }
}
