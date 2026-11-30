import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

/// The microphone path the app runs, end to end, with a recorded WAV file in
/// place of the microphone: recorder, chunker, encrypted saver, then the real
/// transcription pipeline with a scripted engine. Only the input and the
/// model are fakes, so CI proves the wiring without a permission or a model.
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
    // The engine got the whole 10 s chunk, resampled to 16 kHz.
    #expect(abs(heard.total - 10 * AudioChunk.transcriptionSampleRate) < 1_600)
    // The saved file is encrypted and reads back as the same 10 s.
    let stored = try EncryptedAudioReader(mediaFiles: context.mediaFiles).samples(of: segment)
    #expect(abs(stored.count - 10 * AudioChunk.transcriptionSampleRate) < 3_200)

    let rows = try context.database.transcripts.segments(from: .distantPast, to: .distantFuture)
    let row = try #require(rows.first { !$0.text.isEmpty })
    #expect(row.audioSegmentID == segment.id)
    #expect(row.stream == .mic)
    #expect(try context.database.transcripts.search("budget").count == 1)
}

/// Adds up how many samples the scripted engine was given.
private final class SampleCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var total: Int { lock.withLock { count } }

    func add(_ samples: Int) {
        lock.withLock { count += samples }
    }
}
