import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private final class StatusClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 9_000)

    var now: Date { lock.withLock { current } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

@Test func pendingClipCountIsCountedAtMostEveryThirtySeconds() async throws {
    let database = try makeTestDatabase()
    let clock = StatusClock()
    let source = TranscriptionStatusSource(
        work: { "0 chunks transcribed" },
        database: database,
        now: { clock.now }
    )
    _ = try insertAudioSegment(database, startedAt: Date(timeIntervalSince1970: 1_000))
    #expect(await source.statusLine() == "0 chunks transcribed, 1 clips pending")

    _ = try insertAudioSegment(database, startedAt: Date(timeIntervalSince1970: 1_100))
    clock.advance(29)
    #expect(await source.statusLine() == "0 chunks transcribed, 1 clips pending")

    clock.advance(1)
    #expect(await source.statusLine() == "0 chunks transcribed, 2 clips pending")
}

@Test func pendingClipsReachZeroOnceTheQueueDrainsWithAClipThatHadNoWords() async throws {
    let database = try makeTestDatabase()
    let start = Date(timeIntervalSince1970: 2_000)
    let pipeline = TranscriptionPipeline(
        engine: ScriptedEngine { samples in
            samples.first == 0.2 ? [TranscriptSegment(start: 0, end: 1, text: "words")] : []
        },
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )
    let clips: [(samples: [Float], at: TimeInterval)] = [
        (loudSecond, 0),
        (silentSecond, 5),
        ([Float](repeating: 0.3, count: AudioChunk.transcriptionSampleRate), 10),
    ]
    var chunks: [AudioChunk] = []
    for clip in clips {
        let segment = try insertAudioSegment(database, startedAt: start + clip.at)
        chunks.append(
            AudioChunk(
                stream: .system,
                startedAt: start + clip.at,
                samples: clip.samples,
                audioSegmentID: segment.id
            )
        )
    }
    let source = TranscriptionStatusSource(
        work: { await pipeline.statusLine() },
        skipped: { await pipeline.skippedSegments() },
        database: database,
        now: { Date(timeIntervalSince1970: 9_000) }
    )

    for chunk in chunks {
        try await pipeline.handle(chunk)
    }
    await pipeline.waitUntilIdle()

    #expect(try database.transcripts.pendingAudioSegments().count == 1)
    let line = await source.statusLine()
    #expect(line.hasSuffix(", 0 clips pending, 1 to try again at the next launch"))
}
