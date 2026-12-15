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
