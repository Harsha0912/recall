import Foundation
import RecallAudio
import RecallCore
import RecallStorage
import Testing

private let stretchStart = Date(timeIntervalSince1970: 2_000)

private func row(
    _ id: Int64,
    _ from: TimeInterval,
    _ to: TimeInterval,
    _ speaker: String?,
    stream: AudioStream = .system
) -> TranscriptRecord {
    TranscriptRecord(
        id: id,
        stream: stream,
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
    let rows = [row(1, 0, 2, "Me", stream: .mic), row(2, 10, 12, "Speaker 2", stream: .mic)]
    let turns = [SpeakerTurn(start: 0, end: 2, speakerID: "A")]

    let changed = SpeakerRelabel.changedRecords(
        rows,
        turns: turns,
        stretchStart: stretchStart,
        labels: &labels
    )

    #expect(changed.isEmpty)
}

@Test func offlineRefinementLeavesAnOverlappingLineWithoutItsOwnTurnUnknown() {
    var labels = SpeakerLabels(stream: .mic)
    let first = row(1, 0, 8, nil, stream: .mic)
    let second = row(2, 2, 10, nil, stream: .mic)
    let changed = SpeakerRelabel.changedRecords(
        [first, second],
        turns: [SpeakerTurn(start: 2, end: 10, speakerID: "voice")],
        stretchStart: stretchStart,
        labels: &labels
    )
    var expected = second
    expected.speaker = "Speaker 1"
    #expect(changed == [expected])
    #expect(labels.speakerCount == 1)
}

@Test func offlineTurnsMatchFractionalTimesAfterStorageInBothDirections() {
    let start = Date(timeIntervalSince1970: 1_800_000_000.9876)
    func saved(_ id: Int64, _ from: Double, _ to: Double) -> TranscriptRecord {
        TranscriptRecord(
            id: id,
            audioSegmentID: 42,
            stream: .mic,
            startedAt: Date(timeIntervalSince1970: (start + from).timeIntervalSince1970),
            endedAt: Date(timeIntervalSince1970: (start + to).timeIntervalSince1970),
            text: "Line \(id)"
        )
    }
    let first = saved(1, 0, 0.8)
    let second = saved(2, 0.2, 1)
    for (turn, matched) in [
        (SpeakerTurn(start: 0, end: 0.8, speakerID: "voice"), first),
        (SpeakerTurn(start: 0.2, end: 1, speakerID: "voice"), second),
    ] {
        var labels = SpeakerLabels(stream: .mic)
        var expected = matched
        expected.speaker = "Speaker 1"
        let changed = SpeakerRelabel.changedRecords(
            [first, second],
            turns: [turn],
            stretchStart: start,
            labels: &labels
        )
        #expect(changed == [expected])
    }
}

@Test func offlineTurnsShareASavedBoundaryButKeepADistinctSample() {
    let first = row(1, 0, 0.8, nil)
    let next = row(2, 0.2, 1, nil)
    let turn = SpeakerTurn(start: 0, end: 0.8, speakerID: "voice")
    let same = SpeakerTurn(start: 0, end: 0.8.nextDown, speakerID: "voice")
    var labels = SpeakerLabels(stream: .system)
    let changed = SpeakerRelabel.changedRecords(
        [first, next],
        turns: [turn, same],
        stretchStart: stretchStart,
        labels: &labels
    )
    #expect(changed.map(\.id) == [1])

    let sample = 1 / Double(AudioChunk.transcriptionSampleRate)
    let shorter = row(1, 0, 0.8 - sample, nil)
    let shared = SpeakerRelabel.changedRecords(
        [shorter, next],
        turns: [turn],
        stretchStart: stretchStart,
        labels: &labels
    )
    #expect(shared.map(\.id) == [1, 2])
}

@Test func matchingStoredTimesDoesNotBreakAnExactTieBetweenOfflineVoices() {
    let rows = [row(1, 0, 0.5, nil), row(2, 1, 2, "Speaker 7")]
    let turns = [
        SpeakerTurn(start: 0, end: 0.2, speakerID: "B"),
        SpeakerTurn(start: 0.2, end: 0.4, speakerID: "A"),
        SpeakerTurn(start: 1, end: 2, speakerID: "A"),
    ]
    var labels = SpeakerLabels(stream: .system)
    let changed = SpeakerRelabel.changedRecords(
        rows,
        turns: turns,
        stretchStart: stretchStart,
        labels: &labels
    )
    #expect(changed.map(\.id) == [1])
    #expect(changed.first?.speaker == "Speaker 7")
}

@Test func onTheMicANewVoiceNeverBecomesASecondMe() {
    var labels = SpeakerLabels(stream: .mic)
    let live = labels.label(for: "live")
    #expect(live == "Speaker 1")
    let rows = [row(1, 0, 5, live, stream: .mic), row(2, 5, 7, live, stream: .mic)]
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
    #expect(changed.first?.speaker == "Speaker 2")
}

@Test(arguments: ["Me", "Guest"])
func offlineGroupsNeitherReplaceNorCopyStoredNames(name: String) {
    var labels = SpeakerLabels(stream: .mic)
    let rows = [
        row(1, 0, 5, name, stream: .mic),
        row(2, 5, 7, name, stream: .mic),
        row(3, 7, 8, nil, stream: .mic),
        row(4, 8, 9, nil, stream: .mic),
        row(5, 9, 10, nil, stream: .mic),
    ]
    let turns = [
        SpeakerTurn(start: 0, end: 5, speakerID: "A"),
        SpeakerTurn(start: 5, end: 8, speakerID: "B"),
        SpeakerTurn(start: 8, end: 9, speakerID: ""),
    ]
    let changed = SpeakerRelabel.changedRecords(
        rows,
        turns: turns,
        stretchStart: stretchStart,
        labels: &labels
    )
    var expected = rows[2]
    expected.speaker = "Speaker 1"
    #expect(changed == [expected])
    #expect(labels.speakerCount == 1)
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

private enum RelabelChange: CaseIterable, Sendable {
    case unchanged, clipBeforeFinish, clipDuringTurns, transcriptDuringTurns
}

private struct ReplacingDiarizer: Diarizer {
    let beforeReturning: @Sendable () throws -> Void

    func prepare() async throws {}

    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        try beforeReturning()
        return [SpeakerTurn(start: 0, end: 2, speakerID: "offline")]
    }
}

@Test(arguments: RelabelChange.allCases)
private func lateSpeakerTurnsRequireTheOriginalStretch(change: RelabelChange) async throws {
    let database = try makeTestDatabase()
    let first = try insertAudioSegment(database, startedAt: stretchStart)
    let last = try insertAudioSegment(database, startedAt: stretchStart + 1)
    let replace: @Sendable () throws -> Void = {
        if change == .transcriptDuringTurns {
            _ = try database.transcripts.delete(from: last.startedAt, to: last.endedAt)
        } else {
            _ = try database.deleteRecords(from: last.startedAt, to: last.endedAt)
            let replacement = try insertAudioSegment(database, startedAt: last.startedAt)
            #expect(replacement.id == last.id && replacement.file != last.file)
        }
        try database.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: last.id,
                stream: .system,
                startedAt: last.startedAt,
                endedAt: last.endedAt,
                text: change == .transcriptDuringTurns ? "replacement" : "hello"
            )
        )
    }
    let offline = ReplacingDiarizer {
        if change == .clipDuringTurns || change == .transcriptDuringTurns { try replace() }
    }
    let pipeline = TranscriptionPipeline(
        engine: ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "hello")] },
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in offline },
        database: database,
        storedAudio: nil
    )
    for segment in [first, last] {
        try await pipeline.handle(
            AudioChunk(
                stream: .system,
                startedAt: segment.startedAt,
                samples: loudSecond,
                audioSegment: segment
            )
        )
    }
    await pipeline.waitUntilIdle()
    let before = try database.transcripts.segments(from: stretchStart, to: last.endedAt)
    try #require(before.count == 2 && before.allSatisfy { $0.speaker == nil })
    if change == .clipBeforeFinish { try replace() }
    await pipeline.finishStretches()
    let after = try database.transcripts.segments(from: stretchStart, to: last.endedAt)
    #expect(after.map(\.id) == before.map(\.id))
    let current = try database.audioSegments.segment(id: #require(last.id))
    let replaced = change == .clipBeforeFinish || change == .clipDuringTurns
    #expect((current?.file != last.file) == replaced)
    #expect(after.last?.text == (change == .transcriptDuringTurns ? "replacement" : "hello"))
    if change == .unchanged {
        #expect(after.map(\.speaker) == ["Speaker 1", "Speaker 1"])
    } else {
        #expect(after.allSatisfy { $0.speaker == nil })
    }
}

@Test(arguments: [false, true])
func linkedAndUnlinkedAudioBothReceiveOfflineLabels(linkedFirst: Bool) async throws {
    let database = try makeTestDatabase()
    let offline = FixedDiarizer(turns: [SpeakerTurn(start: 0, end: 2, speakerID: "A")])
    let pipeline = TranscriptionPipeline(
        engine: ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "hello")] },
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in offline },
        database: database,
        storedAudio: nil
    )
    for i in 0...1 {
        let time = stretchStart + Double(i)
        let segment =
            (i == 0) == linkedFirst ? try insertAudioSegment(database, startedAt: time) : nil
        try await pipeline.handle(
            AudioChunk(stream: .system, startedAt: time, samples: loudSecond, audioSegment: segment)
        )
    }
    await pipeline.finishStretches()
    let rows = try database.transcripts.segments(from: stretchStart, to: stretchStart + 2)
    #expect(rows.count == 2)
    #expect(rows.allSatisfy { $0.speaker != nil })
    #expect(rows.compactMap(\.audioSegmentID).count == 1)
}
