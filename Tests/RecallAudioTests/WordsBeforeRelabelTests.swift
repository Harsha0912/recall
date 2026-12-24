import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallAudio

private let firstWords = Date(timeIntervalSince1970: 9_000)

private actor HeldDiarizer: Diarizer {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private(set) var calls = 0

    func prepare() async throws {}

    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        calls += 1
        if !open {
            await withCheckedContinuation { waiting.append($0) }
        }
        return [SpeakerTurn(start: 0, end: 600, speakerID: "A")]
    }

    var waitingCount: Int { waiting.count }

    func release() {
        open = true
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }
}

private actor LiveVoices: Diarizer {
    private var calls = 0

    func prepare() async throws {}

    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        calls += 1
        return [SpeakerTurn(start: 0, end: 1, speakerID: "live-\(calls)")]
    }
}

private actor DiscardingEngine: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private weak var target: TranscriptionPipeline?
    private var calls = 0

    func discard(_ pipeline: TranscriptionPipeline) { target = pipeline }

    func prepare() async throws {}

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        calls += 1
        if calls == 2 { await target?.discardBuffered() }
        return [TranscriptSegment(start: 0, end: 1, text: "map")]
    }
}

private func savedChunk(_ database: RecallDatabase, after seconds: TimeInterval) throws
    -> AudioChunk
{
    let time = firstWords.addingTimeInterval(seconds)
    let segment = try insertAudioSegment(database, stream: .mic, startedAt: time)
    return AudioChunk(stream: .mic, startedAt: time, samples: loudSecond, audioSegment: segment)
}

@Test func wordsAfterABreakAreSavedBeforeTheEarlierStretchIsRelabelled() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "hello")] }
    let offline = HeldDiarizer()
    let live = LiveVoices()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in live },
        makeStretchDiarizer: { _ in offline },
        database: database,
        storedAudio: nil
    )
    let chunks = try [0.0, 1.0, 62.0].map { try savedChunk(database, after: $0) }

    for chunk in chunks {
        try await pipeline.handle(chunk)
    }
    try await waitUntil("one clip in the speaker check") { await offline.waitingCount == 1 }

    let early = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(early.map(\.audioSegmentID) == chunks.map(\.audioSegmentID))
    #expect(early.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 3"])
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)

    await offline.release()
    await pipeline.waitUntilIdle()

    let settled = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(settled.map(\.id) == early.map(\.id))
    #expect(settled.map(\.text) == ["hello", "hello", "hello"])
    #expect(settled.map(\.speaker) == ["Speaker 1", "Speaker 1", "Speaker 3"])
    #expect(settled.map(\.audioSegmentID) == early.map(\.audioSegmentID))
    #expect(settled.map(\.startedAt) == early.map(\.startedAt))
    #expect(settled.map(\.endedAt) == early.map(\.endedAt))
    #expect(await engine.calls == 3)
    #expect(await offline.calls == 1)
    #expect(await pipeline.counts().relabeledStretches == 1)
}

@Test func audioWithNoSavedClipIsRelabelledBeforeTheNextStretchIsHeard() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "hello")] }
    let offline = HeldDiarizer()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in offline },
        database: database,
        storedAudio: nil
    )

    for seconds in [0.0, 1.0, 62.0] {
        let time = firstWords.addingTimeInterval(seconds)
        try await pipeline.handle(AudioChunk(stream: .system, startedAt: time, samples: loudSecond))
    }
    try await waitUntil("one clip in the speaker check") { await offline.waitingCount == 1 }

    #expect(try database.transcripts.count() == 2)
    #expect(await engine.calls == 2)

    await offline.release()
    await pipeline.waitUntilIdle()
    #expect(try database.transcripts.count() == 3)
    #expect(await pipeline.counts().relabeledStretches == 1)
}

@Test func aDiscardWhileNewWordsAreHeardLeavesTheEarlierStretchUnlabelled() async throws {
    let database = try makeTestDatabase()
    let engine = DiscardingEngine()
    let offline = HeldDiarizer()
    await offline.release()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in offline },
        database: database,
        storedAudio: nil
    )
    await engine.discard(pipeline)

    try await pipeline.handle(try savedChunk(database, after: 0))
    try await pipeline.handle(try savedChunk(database, after: 60))
    await pipeline.waitUntilIdle()
    await pipeline.finishStretches()

    #expect(await offline.calls == 0)
    #expect(await pipeline.counts().relabeledStretches == 0)
    let kept = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(kept.map(\.text) == ["map", "map"])
    #expect(kept.map(\.speaker) == [nil, nil])

    try await pipeline.handle(try savedChunk(database, after: 120))
    await pipeline.finishStretches()
    #expect(await offline.calls == 1)
    #expect(await pipeline.counts().relabeledStretches == 1)
}
