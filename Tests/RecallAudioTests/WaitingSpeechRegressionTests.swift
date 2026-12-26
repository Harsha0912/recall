import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallAudio

private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let words = [TranscriptSegment(start: 0, end: 1, text: "words")]

private struct VoiceByLevel: Diarizer {
    func prepare() async throws {}

    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        [SpeakerTurn(start: 0, end: 1, speakerID: "voice \(samples[0])")]
    }
}

struct WaitingSpeechRegressionTests {
    @Test func theStatusForgetsAFailureOnceThatClipHasItsWords() async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        _ = try insertAudioSegment(context.database, stream: .mic, startedAt: base)
        let hasFailed = OSAllocatedUnfairLock(initialState: false)
        let pipeline = TranscriptionPipeline(
            engine: ScriptedEngine { _ in
                let failsNow = hasFailed.withLock { failed -> Bool in
                    defer { failed = true }
                    return !failed
                }
                if failsNow { throw EngineFailed() }
                return words
            },
            makeDiarizer: { _ in nil },
            database: context.database,
            storedAudio: FakeStoredAudio()
        )
        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
        #expect(await pipeline.statusLine().contains("1 failed"))

        await pipeline.catchUp()
        await pipeline.waitUntilIdle()
        #expect(await pipeline.statusLine() == "1 chunks transcribed")
    }

    @Test(arguments: [(-3_600.0, true), (30, false), (3_600, true)])
    func aClipFromAheadOfAClockSetBackIsNotHeldBack(age: Double, isTried: Bool) async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let clip = try insertAudioSegment(context.database, stream: .mic, startedAt: base)
        let pipeline = TranscriptionPipeline(
            engine: ScriptedEngine { _ in words },
            makeDiarizer: { _ in nil },
            database: context.database,
            storedAudio: FakeStoredAudio(),
            now: { clip.endedAt + age }
        )
        let worker = try #require(pipeline.heardWords.worker(for: .mic))
        #expect(await worker.catchUpOneSegment(settledOnly: true) == isTried)
        let saved = try context.database.transcripts.segments(
            from: .distantPast,
            to: .distantFuture
        )
        #expect(saved.map(\.text) == (isTried ? ["words"] : []))
    }

    @Test func aClipDeletedWhileItIsHeardUsesUpNoSpeakerNumber() async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let database = context.database
        let deleted = try insertAudioSegment(database, stream: .mic, startedAt: base)
        let kept = try insertAudioSegment(database, stream: .mic, startedAt: base + 60)
        let gone = try #require(deleted.identity)
        let pipeline = TranscriptionPipeline(
            engine: ScriptedEngine { samples in
                if samples[0] == 0.25 {
                    try database.audioSegments.delete(id: gone.id, matchingFile: gone.file)
                }
                return words
            },
            makeDiarizer: { _ in VoiceByLevel() },
            database: database,
            storedAudio: nil
        )
        for (clip, level) in [(deleted, Float(0.25)), (kept, 0.5)] {
            try await pipeline.handle(
                AudioChunk(
                    stream: .mic,
                    startedAt: clip.startedAt,
                    samples: Array(repeating: level, count: 16_000),
                    audioSegment: clip
                )
            )
        }
        await pipeline.waitUntilIdle()
        let rows = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        #expect(rows.map(\.speaker) == ["Speaker 1"])
    }
}
