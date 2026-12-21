import Foundation
import RecallAudio
import RecallCore
import RecallKit
import RecallStorage
import Testing

private struct HalfSecondEngine: TranscriptionEngine {
    let tier = HardwareTier.light
    func prepare() async throws {}
    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        [TranscriptSegment(start: 0, end: 0.5, text: "chunk")]
    }
}

private actor NewVoiceEachTime: Diarizer {
    var calls = 0
    func prepare() async throws {}
    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        calls += 1
        return [SpeakerTurn(start: 0, end: 1, speakerID: "live \(calls)")]
    }
}

private struct OneVoice: Diarizer {
    let id: String
    func prepare() async throws {}
    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        [SpeakerTurn(start: 0, end: Double(samples.count) / 16_000, speakerID: id)]
    }
}

private func scratchDatabase() throws -> RecallDatabase {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-file-tests-\(UUID().uuidString)")
    return try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
}

@Test func aWordCannotExtendPastTheEndOfItsFileOrChunk() async throws {
    let start = Date(timeIntervalSince1970: 10_000)
    let transcriber = FileTranscriber(engine: HalfSecondEngine(), makeDiarizer: { nil })
    let records = try await transcriber.transcribeWhole(
        [Float](repeating: 0.2, count: 6_400),
        stream: .system,
        startedAt: start
    )
    #expect(records.map(\.text) == ["chunk"])
    #expect(records.first?.endedAt == start + 0.4)

    let chunks = try await transcriber.transcribeInChunks(
        [Float](repeating: 0.2, count: 38_400),
        chunkSeconds: 2,
        stream: .mic,
        startedAt: start,
        database: try scratchDatabase()
    )
    #expect(chunks.map(\.endedAt) == [start + 0.5, start + 2.4])
    #expect(chunks.map(\.speaker) == [nil, nil])
}

@Test func microphoneFileLabelsRequireAMatchedVoice() async throws {
    let start = Date(timeIntervalSince1970: 10_000)
    let samples = [Float](repeating: 0.2, count: 16_000)
    for id: String? in [nil, "", "first"] {
        let transcriber = FileTranscriber(
            engine: HalfSecondEngine(),
            makeDiarizer: { id.map { OneVoice(id: $0) } }
        )
        let rows = try await transcriber.transcribeWhole(samples, stream: .mic, startedAt: start)
        let expected = id == "first" ? "Speaker 1" : nil
        #expect(rows.map(\.speaker) == [expected])
        let text = TranscriptFormatter.fileText(rows, fileStart: start)
        #expect(text == "[00:00:00.0 - 00:00:00.5] \(expected ?? "Unknown speaker"): chunk")
    }
}

@Test func chunkedFileRefinesOnlyItsNewRowsWhenSavedTimesOverlap() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let start = Date(timeIntervalSince1970: 10_000)
    var previous: [TranscriptRecord] = []
    for speaker: String? in ["Me", "Guest", "Speaker 9", nil] {
        let saved = try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: start,
                endedAt: start + 0.5,
                speaker: speaker,
                text: "previous"
            )
        )
        previous.append(saved)
    }
    let transcriber = FileTranscriber(
        engine: HalfSecondEngine(),
        makeDiarizer: { nil },
        makeStretchDiarizer: { OneVoice(id: "offline") }
    )
    let rows = try await transcriber.transcribeInChunks(
        [Float](repeating: 0.2, count: 32_000),
        chunkSeconds: 1,
        stream: .mic,
        startedAt: start,
        database: database
    )
    #expect(rows.map(\.text) == ["chunk", "chunk"])
    #expect(rows.map(\.speaker) == ["Speaker 1", "Speaker 1"])
    #expect(rows.map(\.startedAt) == [start, start + 1])
    let stored = try database.transcripts.segments(from: start, to: start + 2)
    #expect(stored.count == previous.count + 2)
    for row in previous {
        #expect(stored.contains(row))
    }
    #expect(try database.transcripts.search("chunk", speaker: "Me").isEmpty)
    #expect(try database.transcripts.search("chunk", speaker: "speaker 1").count == 2)
    let legacy = try database.transcripts.search("previous", speaker: "me")
    #expect(legacy.map(\.record) == [previous[0]])
}

@Test(arguments: [false, true])
func fileOutputSkipsAReplacementWithTheSameRowID(sameText: Bool) async throws {
    struct ReplaceDuringPass: Diarizer {
        let database: RecallDatabase
        let start: Date
        let sameText: Bool
        func prepare() async throws {}
        func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
            let rows = try database.transcripts.segments(from: start, to: start + 1)
            var replacement = try #require(rows.first)
            #expect(replacement.text == "chunk")
            try database.transcripts.delete(from: start, to: start + 1)
            if sameText {
                replacement.speaker = "Speaker 99"
            } else {
                replacement.text = "replacement"
            }
            let saved = try database.transcripts.insert(replacement)
            #expect(saved.id == replacement.id)
            return [SpeakerTurn(start: 0, end: 1, speakerID: "voice")]
        }
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let start = Date(timeIntervalSince1970: 10_000)
    let transcriber = FileTranscriber(
        engine: HalfSecondEngine(),
        makeDiarizer: { nil },
        makeStretchDiarizer: {
            ReplaceDuringPass(database: database, start: start, sameText: sameText)
        }
    )
    let rows = try await transcriber.transcribeInChunks(
        [Float](repeating: 0.2, count: 16_000),
        chunkSeconds: 1,
        stream: .mic,
        startedAt: start,
        database: database
    )
    #expect(rows.isEmpty)
    let kept = try database.transcripts.segments(from: start, to: start + 1)
    #expect(kept.map(\.text) == [sameText ? "chunk" : "replacement"])
    #expect(kept.map(\.speaker) == [sameText ? "Speaker 99" : nil])
}

@Test func aFileIsCutIntoChunksAtTheRightTimes() async throws {
    let start = Date(timeIntervalSince1970: 10_000)
    let fiveSeconds = [Float](repeating: 0.2, count: 5 * 16_000)
    let transcriber = FileTranscriber(engine: HalfSecondEngine(), makeDiarizer: { nil })

    let records = try await transcriber.transcribeInChunks(
        fiveSeconds,
        chunkSeconds: 2,
        stream: .system,
        startedAt: start,
        database: try scratchDatabase()
    )

    #expect(records.map(\.startedAt) == [0.0, 2, 4].map { start.addingTimeInterval($0) })
}

private actor MarkerEngine: TranscriptionEngine {
    let tier = HardwareTier.light
    private(set) var chunks: [[Float]] = []

    func prepare() async throws {}

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        chunks.append(samples)
        guard samples.count >= 4_800 else { return [] }
        guard let index = samples.firstIndex(of: -1) else {
            return [TranscriptSegment(start: 0, end: 0.1, text: "before")]
        }
        let offset = Double(index) / 16_000
        return [TranscriptSegment(start: offset, end: offset + 0.05, text: "marker")]
    }
}

@Test(arguments: [0, 1, 3_200, 4_799, 4_800])
func chunkedFileKeepsTheFinalCueAtItsOriginalTime(tail: Int) async throws {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var samples = (0..<(64_000 + tail)).map { Float($0) / 80_000 }
    let marker = samples.count - 1_600
    samples[marker] = -1
    let engine = MarkerEngine()
    let transcriber = FileTranscriber(engine: engine, makeDiarizer: { nil })
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let records = try await transcriber.transcribeInChunks(
        samples,
        chunkSeconds: 2,
        stream: .system,
        startedAt: start,
        database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    )

    let chunks = await engine.chunks
    let sizes = chunks.map(\.count)
    #expect(sizes == (tail < 4_800 ? [32_000, 32_000 + tail] : [32_000, 32_000, tail]))
    #expect(chunks.joined().elementsEqual(samples))
    let cues = records.filter { $0.text == "marker" }
    try #require(cues.count == 1)
    let expected = start.addingTimeInterval(Double(marker) / 16_000)
    #expect(abs(cues[0].startedAt.timeIntervalSince(expected)) < 1.0 / 16_000)
}

@Test func theChunkedRunEndsWithTheOfflineLabels() async throws {
    let fourSeconds = [Float](repeating: 0.2, count: 4 * 16_000)
    let transcriber = FileTranscriber(
        engine: HalfSecondEngine(),
        makeDiarizer: { NewVoiceEachTime() },
        makeStretchDiarizer: { OneVoice(id: "offline") }
    )

    let records = try await transcriber.transcribeInChunks(
        fourSeconds,
        chunkSeconds: 1,
        stream: .system,
        startedAt: Date(timeIntervalSince1970: 0),
        database: try scratchDatabase()
    )

    #expect(records.count == 4)
    #expect(Set(records.map(\.speaker)) == ["Speaker 1"])
}

@Test func fileTimesPrintFromTheStartOfTheFile() {
    let start = Date(timeIntervalSince1970: 0)
    let record = TranscriptRecord(
        stream: .system,
        startedAt: start.addingTimeInterval(62.5),
        endedAt: start.addingTimeInterval(64),
        speaker: "Speaker 2",
        text: "Shall we start?"
    )

    #expect(
        TranscriptFormatter.fileText([record], fileStart: start)
            == "[00:01:02.5 - 00:01:04.0] Speaker 2: Shall we start?"
    )
    #expect(TranscriptFormatter.fileText([], fileStart: start) == "No speech found.")
}

@Test func transcriptJSONHasOneRowPerSegment() throws {
    let record = TranscriptRecord(
        stream: .mic,
        startedAt: Date(timeIntervalSince1970: 0),
        endedAt: Date(timeIntervalSince1970: 1),
        speaker: "Me",
        text: "hello"
    )

    let json = try TranscriptFormatter.json([record])

    #expect(json.contains("\"speaker\" : \"Me\""))
    #expect(json.contains("\"start\" : \"1970-01-01T00:00:00Z\""))
    #expect(try TranscriptFormatter.json([TranscriptRecord]()) == "[]")
}

@Test func transcriptTextCannotSendEscapeCodesToTheTerminal() {
    let start = Date(timeIntervalSince1970: 0)
    let record = TranscriptRecord(
        stream: .mic,
        startedAt: start,
        endedAt: start.addingTimeInterval(1),
        speaker: "Ann\u{1B}]0;owned\u{07}",
        text: "hello\u{1B}[2Jthere"
    )

    let printed = [
        TranscriptFormatter.text([record]),
        TranscriptFormatter.fileText([record], fileStart: start),
        TranscriptFormatter.text([TranscriptHit(record: record, snippet: "x\u{1B}[31my")]),
    ]

    for output in printed {
        #expect(!output.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x07 })
    }
}

@Test func plainTextSuggestsANameButJSONKeepsTheOriginalSpeaker() throws {
    let start = Date(timeIntervalSince1970: 0)
    let records = [
        TranscriptRecord(
            stream: .mic,
            startedAt: start,
            endedAt: start.addingTimeInterval(1),
            speaker: "Me",
            text: "Hi, my name is Jordan."
        ),
        TranscriptRecord(
            stream: .mic,
            startedAt: start.addingTimeInterval(1),
            endedAt: start.addingTimeInterval(2),
            speaker: "Me",
            text: "Let's start."
        ),
    ]

    let text = TranscriptFormatter.fileText(records, fileStart: start)

    #expect(text.contains("Me (possibly Jordan): Let's start."))
    let listed = TranscriptFormatter.text(records, timeZone: .gmt)
    #expect(listed.contains("Me (possibly Jordan) (mic)  Let's start."))
    let json = try TranscriptFormatter.json(records)
    let rows = try #require(
        JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: String]]
    )
    #expect(rows.map { $0["speaker"] } == ["Me", "Me"])
}
