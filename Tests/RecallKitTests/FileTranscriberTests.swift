import Foundation
import RecallAudio
import RecallCore
import RecallKit
import RecallStorage
import Testing

/// Says "chunk" once per call, over the first half second.
private struct HalfSecondEngine: TranscriptionEngine {
    let tier = HardwareTier.light
    func prepare() async throws {}
    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        [TranscriptSegment(start: 0, end: 0.5, text: "chunk")]
    }
}

/// Hears a new voice in every call, like a live diarizer that splits people.
private actor NewVoiceEachTime: Diarizer {
    var calls = 0
    func prepare() async throws {}
    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        calls += 1
        return [SpeakerTurn(start: 0, end: 1, speakerID: "live \(calls)")]
    }
}

/// One voice for the whole audio it is given.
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
