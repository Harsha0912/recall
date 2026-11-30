import AVFoundation
import Foundation
import RecallAudio
import RecallCore
import RecallKit
import RecallStorage
import Testing

/// Counts the samples it is given and says how many.
private actor SampleCountingEngine: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private(set) var sampleCounts: [Int] = []
    func prepare() async throws {}
    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        sampleCounts.append(samples.count)
        return [TranscriptSegment(start: 0, end: 1, text: "\(samples.count) samples")]
    }
}

/// Writes two seconds of a 440 Hz tone as a 48 kHz stereo WAV file.
private func writeTone(to url: URL) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let frames = AVAudioFrameCount(96_000)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    for channel in 0..<2 {
        let samples = try #require(buffer.floatChannelData?[channel])
        for frame in 0..<Int(frames) {
            samples[frame] = 0.3 * sin(2 * .pi * 440 * Float(frame) / 48_000)
        }
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
}

@Test func theCatchUpReadsAnEncryptedSavedFile() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-stored-audio-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    let plain = folder.appendingPathComponent("tone.wav")
    try writeTone(to: plain)
    let start = Date(timeIntervalSince1970: 1_000)
    let path = try files.write(
        contentsOf: plain,
        kind: .audio,
        startedAt: start,
        fileExtension: "wav"
    )
    _ = try database.audioSegments.insert(
        AudioSegment(
            stream: .mic,
            file: path,
            startedAt: start,
            endedAt: start.addingTimeInterval(2),
            bytes: 1
        )
    )
    let engine = SampleCountingEngine()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: EncryptedAudioReader(mediaFiles: LazyMediaFiles { files })
    )

    await pipeline.catchUp()
    await pipeline.waitUntilIdle()

    // Two seconds at 16 kHz mono, give or take the converter's edges.
    let counts = await engine.sampleCounts
    #expect(counts.count == 1)
    #expect(abs((counts.first ?? 0) - 32_000) < 200)
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
    #expect(await pipeline.counts().caughtUp == 1)
}
