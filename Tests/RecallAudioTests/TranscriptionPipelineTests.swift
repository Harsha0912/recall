import Foundation
import RecallAudio
import RecallCore
import RecallStorage
import Testing

private let start = Date(timeIntervalSince1970: 1_000)

private func chunk(
    _ samples: [Float] = loudSecond,
    stream: AudioStream = .system,
    at seconds: TimeInterval = 0,
    segment: Int64? = nil
) -> AudioChunk {
    AudioChunk(
        stream: stream,
        startedAt: start.addingTimeInterval(seconds),
        samples: samples,
        audioSegmentID: segment
    )
}

@Test func theEngineRunsBeforeTheDiarizer() async throws {
    let log = CallLog()
    let engine = ScriptedEngine(log: log) { _ in [TranscriptSegment(start: 0, end: 1, text: "hi")] }
    let diarizer = FixedDiarizer(turns: [], log: log)
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in diarizer },
        database: try makeTestDatabase(),
        storedAudio: nil
    )

    try await pipeline.handle(chunk())
    await pipeline.waitUntilIdle()

    #expect(await log.events == ["engine", "diarizer"])
}

@Test func chunkTimesBecomeWallClockTimes() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { _ in [TranscriptSegment(start: 0.5, end: 0.9, text: "hello")] }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )

    try await pipeline.handle(chunk(at: 30))
    await pipeline.waitUntilIdle()

    let saved = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.count == 1)
    #expect(saved.first?.startedAt == start.addingTimeInterval(30.5))
    #expect(saved.first?.endedAt == start.addingTimeInterval(30.9))
}

@Test(arguments: [0.0, 0.04, 0.08])
func aPaddedWordDoesNotExtendTheTranscriptIntoAGap(overrun: Double) async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let engine = ScriptedEngine { _ in
        [TranscriptSegment(start: 0.25, end: 1 + overrun, text: "atlas")]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio()
    )

    try await pipeline.handle(chunk(segment: segment.id))
    await pipeline.waitUntilIdle()
    let saved = try database.transcripts.segments(from: start, to: start + 2)
    #expect(saved.map(\.text) == ["atlas"])
    #expect(saved.first?.startedAt == start + 0.25)
    #expect(saved.first?.endedAt == segment.endedAt)
    #expect(try database.transcripts.segments(from: start + 1.02, to: start + 1.06).isEmpty)
    let removed = try database.deleteRecords(from: start + 1.02, to: start + 1.06)
    #expect(removed.transcriptSegments == 0)
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
}

@Test(arguments: [1.0, 1.04], [false, true])
func aLateWordStaysWithItsRecording(onset: Double, catchUp: Bool) async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let engine = ScriptedEngine { _ in
        [TranscriptSegment(start: onset, end: 1.08, text: "atlas")]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio()
    )
    if catchUp {
        await pipeline.catchUp()
    } else {
        try await pipeline.handle(chunk(segment: segment.id))
    }
    await pipeline.waitUntilIdle()
    let saved = try database.transcripts.segments(from: start, to: start + 1)
    let row = try #require(saved.first)
    #expect(saved.count == 1)
    #expect(row.text == "atlas")
    #expect(row.audioSegmentID == segment.id)
    #expect(row.startedAt >= start && row.startedAt < segment.endedAt)
    #expect(row.endedAt == segment.endedAt)
    #expect(try database.transcripts.segments(from: start + 1, to: start + 2).isEmpty)
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
    #expect(await pipeline.counts().emptyWithSound == 0)
    let removed = try database.deleteRecords(from: start + 1.02, to: start + 1.06)
    #expect(removed.transcriptSegments == 0)
}

@Test(arguments: [
    ("atlas", "my password", "is canaryvalue", "my password", "is [REDACTED:password]"),
    ("atlas", "my password is", "canaryvalue", "my password is", "[REDACTED:password]"),
    ("my password is", "canaryvalue", "orchard", "[REDACTED:password]", "orchard"),
    ("atlas", "launch", "orchard", "launch", "orchard"),
])
func lateWordsPreserveMaskingAndText(example: (String, String, String, String, String)) async throws
{
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let engine = ScriptedEngine { samples in
        samples[0] < 0.15
            ? [
                TranscriptSegment(start: 0, end: 0.75, text: example.0),
                TranscriptSegment(start: 1.0, end: 1.08, text: example.1),
            ]
            : [TranscriptSegment(start: 0, end: 0.8, text: example.2)]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio(level: 0.1)
    )
    await pipeline.catchUp()
    await pipeline.waitUntilIdle()
    try await pipeline.handle(chunk(at: 2))
    await pipeline.waitUntilIdle()
    let rows = try database.transcripts.segments(from: start, to: start + 3)
    #expect(rows.map(\.text) == [example.0, example.3, example.4])
    #expect(rows.prefix(2).allSatisfy { $0.audioSegmentID == segment.id })
    #expect(try database.transcripts.segments(from: start + 1, to: start + 2).isEmpty)
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
}

@Test func catchUpKeepsTheOriginalMaskingWindowWhenAWordOverruns() async throws {
    let database = try makeTestDatabase()
    let first = try insertAudioSegment(database, startedAt: start, seconds: 0.96)
    let engine = ScriptedEngine { samples in
        samples[0] < 0.15
            ? [TranscriptSegment(start: 0, end: 1.04, text: "my password is")]
            : [TranscriptSegment(start: 0, end: 0.8, text: "hunter2")]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio(level: 0.1)
    )
    await pipeline.catchUp()
    await pipeline.waitUntilIdle()
    try await pipeline.handle(chunk(at: 11))
    await pipeline.waitUntilIdle()

    let rows = try database.transcripts.segments(from: start, to: start + 12)
    #expect(rows.first?.endedAt == first.endedAt)
    #expect(rows.map(\.text) == ["my password is", "[REDACTED:password]"])
}

@Test func chunksOfOneStreamAreSavedInOrder() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { samples in
        [TranscriptSegment(start: 0, end: 1, text: "level \(samples[0])")]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )

    for index in 1...3 {
        let samples = [Float](repeating: Float(index) / 10, count: 16_000)
        try await pipeline.handle(chunk(samples, at: Double(index)))
    }
    await pipeline.waitUntilIdle()

    let texts = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        .map(\.text)
    #expect(texts == ["level 0.1", "level 0.2", "level 0.3"])
}

@Test func spokenCardNumbersAreRedactedBeforeSaving() async throws {
    let database = try makeTestDatabase()
    let spoken =
        "my card is four two four two four two four two four two four two four two four two"
    let engine = ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: spoken)] }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )

    try await pipeline.handle(chunk())
    await pipeline.waitUntilIdle()

    let text = try database.transcripts.segments(from: .distantPast, to: .distantFuture).first?.text
    #expect(text == "my card is \(RedactionRule.cardNumber.mask)")
}

@Test func silentAudioIsMarkedDoneWithAnEmptyRow() async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let pipeline = TranscriptionPipeline(
        engine: ScriptedEngine { _ in [] },
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )

    try await pipeline.handle(chunk(silentSecond, segment: segment.id))
    await pipeline.waitUntilIdle()

    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
    #expect(await pipeline.counts().emptyWithSound == 0)
}

@Test func noTextForLoudAudioLeavesTheSegmentPending() async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let engine = ScriptedEngine { _ in [] }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio()
    )

    try await pipeline.handle(chunk(loudSecond, segment: segment.id))
    await pipeline.waitUntilIdle()

    let counts = await pipeline.counts()
    #expect(counts.emptyWithSound == 1)
    #expect(counts.failed == 0)
    #expect(await engine.calls == 1)
    #expect(try database.transcripts.pendingAudioSegments().map(\.id) == [segment.id])
    #expect(await pipeline.statusLine().contains("1 empty with sound"))
}

@Test func aFailedDiarizerKeepsTheText() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "still here")] }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in FailingDiarizer() },
        database: database,
        storedAudio: nil
    )

    try await pipeline.handle(chunk(stream: .mic))
    await pipeline.waitUntilIdle()

    let saved = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.text) == ["still here"])
    #expect(saved.first?.speaker == SpeakerLabels.me)
}

@Test func anEngineFailureLeavesSavedAudioPending() async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let pipeline = TranscriptionPipeline(
        engine: ScriptedEngine { _ in throw EngineFailed() },
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )

    try await pipeline.handle(chunk(segment: segment.id))
    await pipeline.waitUntilIdle()

    #expect(await pipeline.counts().failed == 1)
    #expect(try database.transcripts.pendingAudioSegments().map(\.id) == [segment.id])
}

@Test func aPasswordSpokenInTheNextChunkIsMasked() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { samples in
        samples[0] < 0.15
            ? [TranscriptSegment(start: 0.2, end: 0.9, text: "my password is")]
            : [TranscriptSegment(start: 0.1, end: 0.8, text: "hunter2 correct horse")]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )

    for index in 1...2 {
        let samples = [Float](repeating: Float(index) / 10, count: 16_000)
        try await pipeline.handle(chunk(samples, stream: .mic, at: Double(index)))
    }
    await pipeline.waitUntilIdle()

    let texts = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        .map(\.text)
    #expect(texts.first == "my password is")
    #expect(texts.count == 2)
    #expect(!texts.joined().contains("hunter2"))
}

@Test func theNextSegmentReceivesOnlyTheEndOfTheMaskedTranscript() async throws {
    let engine = ScriptedEngine { _ in
        [
            TranscriptSegment(
                start: 0,
                end: 1,
                text: "earlier unrelated words my password is hunter2 and my password is."
            )
        ]
    }
    let transcriber = ChunkTranscriber(engine: engine, diarizer: nil)
    let heard = try await transcriber.listen(to: loudSecond)
    var labels = SpeakerLabels(stream: .mic)
    var previous: TranscriptRedactor.Spoken?
    _ = transcriber.records(
        from: heard,
        stream: .mic,
        startedAt: start,
        audioSegmentID: nil,
        labels: &labels,
        previous: &previous
    )

    let cue = try #require(previous)
    #expect(cue.text == "my password is [REDACTED:password] and my password is")
    let next = transcriber.redactor.redact(
        "hunter3",
        startingAt: start.addingTimeInterval(2),
        after: cue
    )
    #expect(next == "[REDACTED:password]")
}

@Test(arguments: [false, true])
func twoLateWordsSurviveStorageAndKeepMasking(catchUp: Bool) async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, startedAt: start)
    let engine = ScriptedEngine { _ in
        [
            TranscriptSegment(start: 1.0, end: 1.04, text: "my password is"),
            TranscriptSegment(start: 1.04, end: 1.08, text: "canaryvalue"),
        ]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: FakeStoredAudio(level: 0.1)
    )
    if catchUp {
        await pipeline.catchUp()
    } else {
        try await pipeline.handle(chunk(segment: segment.id))
    }
    await pipeline.waitUntilIdle()
    let rows = try database.transcripts.segments(from: start, to: start + 1)
    #expect(rows.count == 2)
    #expect(rows.map(\.text).sorted() == ["my password is", "[REDACTED:password]"].sorted())
    #expect(rows.allSatisfy { $0.audioSegmentID == segment.id && $0.endedAt == segment.endedAt })
    #expect(Set(rows.map(\.startedAt)).count == 1)
    #expect(try database.transcripts.segments(from: start + 1, to: start + 2).isEmpty)
    let gap = try database.deleteRecords(from: start + 1.02, to: start + 1.06)
    #expect(gap.transcriptSegments == 0)
    let removed = try database.deleteRecords(from: start, to: start + 1)
    #expect(removed.transcriptSegments == 2)
    #expect(try database.transcripts.segments(from: start, to: start + 2).isEmpty)
}
