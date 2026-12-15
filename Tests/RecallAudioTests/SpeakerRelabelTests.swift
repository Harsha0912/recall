import Foundation
import RecallAudio
import RecallCore
import RecallStorage
import Testing

private let stretchStart = Date(timeIntervalSince1970: 2_000)

private func row(_ id: Int64, _ from: TimeInterval, _ to: TimeInterval, _ speaker: String?)
    -> TranscriptRecord
{
    TranscriptRecord(
        id: id,
        stream: .system,
        startedAt: stretchStart.addingTimeInterval(from),
        endedAt: stretchStart.addingTimeInterval(to),
        speaker: speaker,
        text: "words"
    )
}

@Test func twoLiveNamesForOneVoiceBecomeOneName() {
    var labels = SpeakerLabels(stream: .system)
    _ = labels.label(for: "1")
    _ = labels.label(for: "2")
    _ = labels.label(for: "3")
    let rows = [
        row(1, 0, 4, "Speaker 1"),
        row(2, 4, 6, "Speaker 2"),
        row(3, 6, 8, "Speaker 3"),
    ]
    let turns = [
        SpeakerTurn(start: 0, end: 4, speakerID: "A"),
        SpeakerTurn(start: 4, end: 6, speakerID: "B"),
        SpeakerTurn(start: 6, end: 8, speakerID: "A"),
    ]

    let changed = SpeakerRelabel.changedRecords(
        rows,
        turns: turns,
        stretchStart: stretchStart,
        labels: &labels
    )

    #expect(changed.map(\.id) == [3])
    #expect(changed.first?.speaker == "Speaker 1")
}

@Test func oneLiveNameForTwoVoicesGetsANewName() {
    var labels = SpeakerLabels(stream: .system)
    _ = labels.label(for: "1")
    let rows = [row(1, 0, 5, "Speaker 1"), row(2, 5, 7, "Speaker 1")]
    let turns = [
        SpeakerTurn(start: 0, end: 5, speakerID: "A"),
        SpeakerTurn(start: 5, end: 7, speakerID: "B"),
    ]

    let changed = SpeakerRelabel.changedRecords(
        rows,
        turns: turns,
        stretchStart: stretchStart,
        labels: &labels
    )

    #expect(changed.map(\.id) == [2])
    #expect(changed.first?.speaker == "Speaker 2")
}

@Test func rowsTheOfflineDiarizerMissedKeepTheirNames() {
    var labels = SpeakerLabels(stream: .mic)
    let rows = [row(1, 0, 2, "Me"), row(2, 10, 12, "Speaker 2")]
    let turns = [SpeakerTurn(start: 0, end: 2, speakerID: "A")]

    let changed = SpeakerRelabel.changedRecords(
        rows,
        turns: turns,
        stretchStart: stretchStart,
        labels: &labels
    )

    #expect(changed.isEmpty)
}

@Test func onTheMicANewVoiceNeverBecomesASecondMe() {
    var labels = SpeakerLabels(stream: .mic)
    let rows = [row(1, 0, 5, "Me"), row(2, 5, 7, "Me")]
    let turns = [
        SpeakerTurn(start: 0, end: 5, speakerID: "A"),
        SpeakerTurn(start: 5, end: 7, speakerID: "B"),
    ]

    let changed = SpeakerRelabel.changedRecords(
        rows,
        turns: turns,
        stretchStart: stretchStart,
        labels: &labels
    )

    #expect(changed.count == 1)
    #expect(changed.first?.id == 2)
    #expect(changed.first?.speaker != "Me")
}

@Test func aBreakBetweenChunksRelabelsTheStretchBeforeIt() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "hello")] }
    actor CountingDiarizer: Diarizer {
        var calls = 0
        func prepare() async throws {}
        func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
            calls += 1
            return [SpeakerTurn(start: 0, end: 1, speakerID: "live-\(calls)")]
        }
    }
    let offline = FixedDiarizer(turns: [SpeakerTurn(start: 0, end: 600, speakerID: "A")])
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in CountingDiarizer() },
        makeStretchDiarizer: { _ in offline },
        database: database,
        storedAudio: nil
    )
    let base = Date(timeIntervalSince1970: 0)

    for seconds in [0.0, 1.0, 62.0] {
        let chunk = AudioChunk(
            stream: .system,
            startedAt: base.addingTimeInterval(seconds),
            samples: loudSecond
        )
        try await pipeline.handle(chunk)
    }
    await pipeline.waitUntilIdle()

    let speakers = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        .map(\.speaker)
    #expect(speakers == ["Speaker 1", "Speaker 1", "Speaker 3"])
    #expect(await pipeline.counts().relabeledStretches == 1)

    await pipeline.finishStretches()
    #expect(await pipeline.counts().relabeledStretches == 2)
}

@Test(arguments: [false, true])
func discardInvalidatesInFlightSpeakerTurns(atBreak: Bool) async throws {
    actor InterruptedDiarizer: Diarizer {
        weak var target: TranscriptionPipeline?
        var calls = 0

        func interrupt(_ pipeline: TranscriptionPipeline) { target = pipeline }
        func prepare() async throws {}
        func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
            calls += 1
            if calls == 1 { await target?.discardBuffered() }
            return [SpeakerTurn(start: 0, end: 1, speakerID: "old")]
        }
    }

    let database = try makeTestDatabase()
    let offline = InterruptedDiarizer()
    let pipeline = TranscriptionPipeline(
        engine: ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "map")] },
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in offline },
        database: database,
        storedAudio: nil
    )
    await offline.interrupt(pipeline)
    func submit(_ time: Date) async throws {
        try await pipeline.handle(AudioChunk(stream: .system, startedAt: time, samples: loudSecond))
    }
    try await submit(stretchStart)
    if atBreak { try await submit(stretchStart + 60) }
    await pipeline.finishStretches()

    #expect(await offline.calls == 1)
    #expect(await pipeline.counts().relabeledStretches == 0)
    let kept = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(kept.count == (atBreak ? 2 : 1))
    #expect(kept.allSatisfy { $0.speaker == nil })

    try await submit(stretchStart + 120)
    await pipeline.finishStretches()
    #expect(await pipeline.counts().relabeledStretches == 1)
}

@Test func discardingDropsTheOpenStretchWithoutRelabelling() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "hello")] }
    let offline = FixedDiarizer(turns: [SpeakerTurn(start: 0, end: 600, speakerID: "A")])
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in offline },
        database: database,
        storedAudio: nil
    )
    let chunk = AudioChunk(stream: .mic, startedAt: Date(), samples: loudSecond)
    try await pipeline.handle(chunk)
    await pipeline.waitUntilIdle()

    await pipeline.discardBuffered()
    await pipeline.finishStretches()

    #expect(await pipeline.counts().relabeledStretches == 0)
    #expect(await pipeline.queuedCount() == 0)
}
