import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

@Test func recordedAudioGoesFromTheMicPathToASearchableTranscript() async throws {
    let context = try makeTestContext()
    let wav = context.dataDirectory.appendingPathComponent("fixture.wav")
    try writeWAVFixture(to: wav)
    let heard = SampleCounter()
    let engine = ScriptedEngine { samples in
        heard.add(samples.count)
        return [TranscriptSegment(start: 1, end: 7, text: "the quarterly budget review")]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: context.database,
        storedAudio: EncryptedAudioReader(mediaFiles: context.mediaFiles)
    )
    let mic = FakeAudioInput()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: pipeline,
        inputs: [.mic: mic],
        options: AudioRecorderOptions(),
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false
    )

    try await recorder.start()
    mic.push(try readResampled(wav), startingAt: Date())
    await recorder.stop()
    await recorder.waitForChunkHandler()
    await pipeline.waitUntilIdle()

    let segment = try #require(
        try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
            .first
    )
    #expect(segment.stream == .mic)
    #expect(abs(heard.total - 10 * AudioChunk.transcriptionSampleRate) < 1_600)
    let stored = try EncryptedAudioReader(mediaFiles: context.mediaFiles).samples(of: segment)
    #expect(abs(stored.count - 10 * AudioChunk.transcriptionSampleRate) < 3_200)

    let rows = try context.database.transcripts.segments(from: .distantPast, to: .distantFuture)
    let row = try #require(rows.first { !$0.text.isEmpty })
    #expect(row.audioSegmentID == segment.id)
    #expect(row.stream == .mic)
    #expect(try context.database.transcripts.search("budget").count == 1)
}

private final class SampleCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var total: Int { lock.withLock { count } }

    func add(_ samples: Int) {
        lock.withLock { count += samples }
    }
}
