import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let spoken = [10: "my password is", 19: "orchard then coffee", 28: "one moment"]

private func sound(at second: Int) -> [Float] {
    Array(repeating: Float(second) / 64, count: AudioChunk.transcriptionSampleRate)
}

private struct SoundBySecond: StoredAudioReader {
    func samples(of segment: AudioSegment) throws -> [Float] {
        sound(at: Int(segment.startedAt.timeIntervalSince(base).rounded()))
    }
}

private func texts(in database: RecallDatabase) throws -> [String] {
    try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        .sorted { $0.startedAt < $1.startedAt }.map(\.text)
}

struct ClipPasswordOrderRegressionTests {
    private func written(
        _ words: [String],
        at second: Double,
        after line: String? = nil,
        wordsMayBeMissing: Bool = false
    ) -> [String] {
        var labels = SpeakerLabels(stream: .mic)
        var previous: TranscriptRedactor.Spoken?
        let known = line.map { text in
            SpokenLine(
                stream: .mic,
                startedAt: base + second - 1,
                words: TranscriptRedactor.Spoken(redactedText: text, endedAt: base + second)
            )
        }
        return ChunkTranscriber(engine: ScriptedEngine { _ in [] }, diarizer: nil).records(
            from: ChunkTranscriber.Heard(
                segments: words.enumerated().map { index, text in
                    TranscriptSegment(start: Double(index), end: Double(index) + 1, text: text)
                },
                speakerIDs: words.map { _ in nil }
            ),
            stream: .mic,
            startedAt: base + second,
            audioEnd: .distantFuture,
            audioSegmentID: nil,
            labels: &labels,
            previous: &previous,
            around: [known].compactMap { $0 },
            wordsMayBeMissing: wordsMayBeMissing
        ).map(\.text)
    }

    @Test func aPasswordCueInsideAClipBeatsAnOlderLine() {
        #expect(
            written(["my password is", "orchard then coffee"], at: 11, after: "one moment")
                == ["my password is", "[REDACTED:password] then coffee"]
        )
    }

    @Test func numbersThatDirectlyFollowKnownWordsStay() {
        let address = ["4812 main street"]
        #expect(
            written(address, at: 20, after: "see you there", wordsMayBeMissing: true) == address
        )
        #expect(
            written(address, at: 20, wordsMayBeMissing: true)
                == ["[REDACTED:password] main street"]
        )
    }

    @Test func numbersAtTheStartOfASuppliedFileStay() async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let pipeline = TranscriptionPipeline(
            engine: ScriptedEngine { _ in
                [TranscriptSegment(start: 0, end: 1, text: "4812 main street")]
            },
            makeDiarizer: { _ in nil },
            database: context.database,
            storedAudio: nil
        )
        try await pipeline.handle(
            AudioChunk(stream: .mic, startedAt: base, samples: loudSecond)
        )
        await pipeline.waitUntilIdle()
        #expect(try texts(in: context.database) == ["4812 main street"])
    }

    @Test func waitingClipsAreFollowedBackToThePasswordCue() async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let pipeline = TranscriptionPipeline(
            engine: ScriptedEngine { samples in
                let second = Int((samples[0] * 64).rounded())
                return [TranscriptSegment(start: 0, end: 1, text: spoken[second] ?? "unknown")]
            },
            makeDiarizer: { _ in nil },
            database: context.database,
            storedAudio: SoundBySecond()
        )
        for second in [10, 19] {
            _ = try insertAudioSegment(
                context.database,
                stream: .mic,
                startedAt: base + Double(second)
            )
        }
        let live = try insertAudioSegment(context.database, stream: .mic, startedAt: base + 28)
        try await pipeline.handle(
            AudioChunk(
                stream: .mic,
                startedAt: live.startedAt,
                samples: sound(at: 28),
                audioSegment: live
            )
        )
        await pipeline.waitUntilIdle()
        #expect(
            try texts(in: context.database)
                == ["my password is", "[REDACTED:password] then coffee", "one moment"]
        )
    }
}
