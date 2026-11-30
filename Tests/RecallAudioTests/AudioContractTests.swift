import Foundation
import RecallAudio
import RecallCore
import RecallStorage
import Testing

/// A stand-in engine, the way CI tests transcription without a model.
private struct FakeEngine: TranscriptionEngine {
    let tier = HardwareTier.light
    func prepare() async throws {}
    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        samples.isEmpty ? [] : [TranscriptSegment(start: 0, end: 1, text: "hello")]
    }
}

private func makeContext() throws -> CaptureContext {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-audio-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let database = try RecallDatabase(
        databaseURL: folder.appendingPathComponent("recall.db"),
        keyStore: InMemoryKeyStore()
    )
    return CaptureContext(
        config: RecallConfig(dataDirectory: folder),
        hardware: .light,
        database: database,
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: DatabaseKey.random(),
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    )
}

@Test func aChunkKnowsItsLengthAndEndTime() {
    let start = Date(timeIntervalSince1970: 100)
    let chunk = AudioChunk(
        stream: .system,
        startedAt: start,
        samples: Array(repeating: 0, count: 32_000)
    )

    #expect(chunk.sampleRate == AudioChunk.transcriptionSampleRate)
    #expect(chunk.duration == 2)
    #expect(chunk.endedAt == Date(timeIntervalSince1970: 102))
}

@Test func engineTimesAreRelativeToTheChunk() async throws {
    let segments = try await FakeEngine().transcribe(samples: [0.1, 0.2])

    #expect(segments == [TranscriptSegment(start: 0, end: 1, text: "hello")])
    #expect(try await FakeEngine().transcribe(samples: []).isEmpty)
}

@Test func recorderIsNamedAudioAndIsOffBeforeStart() async throws {
    // Never started here: start() would use the real microphone.
    let recorder = AudioRecorder(context: try makeContext())

    #expect(recorder.name == "Audio")
    #expect(await recorder.statusLine() == "mic off, system off, 0 clips saved")
}
