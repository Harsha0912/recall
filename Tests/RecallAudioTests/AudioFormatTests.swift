import AVFoundation
import Foundation
import Testing

@testable import RecallAudio

/// How many times the signal crosses zero going up: its frequency per second.
private func upwardCrossings(_ samples: [Float]) -> Int {
    zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
}

/// The same samples in both channels of a stereo buffer.
private func stereoBuffer(_ left: [Float], rate: Double) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
    let frames = AVAudioFrameCount(left.count)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    let channels = try #require(buffer.floatChannelData)
    buffer.frameLength = frames
    for channel in 0..<2 {
        for index in left.indices {
            channels[channel][index] = left[index]
        }
    }
    return buffer
}

@Test func resamplerTurns48kStereoInto16kMono() throws {
    let tone = TestAudio.tone(seconds: 1, frequency: 440, rate: 48_000)
    let buffer = try stereoBuffer(tone, rate: 48_000)
    let resampler = try AudioResampler(from: buffer.format)

    // Fed in ten pieces, like a device would.
    var output: [Float] = []
    let piece = 4_800
    for offset in stride(from: 0, to: tone.count, by: piece) {
        let part = try stereoBuffer(Array(tone[offset..<offset + piece]), rate: 48_000)
        output += resampler.convert(part)
    }

    // The converter holds back a few milliseconds for its filter, so the
    // output is a little short until the next buffer arrives.
    #expect(abs(output.count - 16_000) < 400)
    let seconds = Double(output.count) / 16_000
    #expect(abs(Double(upwardCrossings(output)) / seconds - 440) < 3)
    // Mixing two equal channels keeps the level instead of doubling it.
    #expect((0.2...0.45).contains(output.map(abs).max() ?? 0))
}

@Test func aacFileIsSmallMonoAnd16k() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-aac-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("clip.m4a")

    try AACFileWriter.write(TestAudio.syllables(seconds: 10), to: url)

    let file = try AVAudioFile(forReading: url)
    let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
    #expect(file.fileFormat.sampleRate == 16_000)
    #expect(file.fileFormat.channelCount == 1)
    #expect(abs(Double(file.length) / 16_000 - 10) < 0.2)
    // 24 kbps for 10 s is 30 KB, plus about 23 KB of empty space that
    // AVAudioFile always reserves at the start of an m4a for metadata.
    #expect(size < 60_000)
}

/// Writes a 44.1 kHz stereo WAV file: 1 s of silence, 6 s of syllables,
/// 3 s of silence. The test makes its own fixture, so the repo needs none.
func writeWAVFixture(to url: URL) throws {
    let rate = 44_100.0
    let mono = TestAudio.syllables(seconds: 6)
    // Repeat each 16 kHz sample to get roughly 44.1 kHz. Good enough for a fixture.
    let stretched = (0..<Int(6 * rate)).map {
        mono[min(Int(Double($0) * 16_000 / rate), mono.count - 1)]
    }
    let audio =
        Array(repeating: Float(0), count: Int(rate)) + stretched
        + Array(repeating: Float(0), count: Int(3 * rate))
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: rate,
        AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    try file.write(from: try stereoBuffer(audio, rate: rate))
}

/// Reads a sound file in device-sized pieces and resamples it, the way
/// `MicrophoneInput` does with live buffers.
func readResampled(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let resampler = try AudioResampler(from: file.processingFormat)
    var output: [Float] = []
    let buffer = try #require(
        AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096)
    )
    while file.framePosition < file.length {
        try file.read(into: buffer)
        output += resampler.convert(buffer)
    }
    return output
}

@Test func wavFixtureResamplesToTheRightLength() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-fixture-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeWAVFixture(to: url)

    let samples = try readResampled(url)

    #expect(abs(Double(samples.count) / 16_000 - 10) < 0.05)
}

@Test func systemAudioDoesNotSilenceAppsStartedNextToRecall() {
    let configuration = ScreenCaptureAudioSource.configuration

    // With this on, sound from apps launched by the same terminal or app
    // arrived as zeros. Recall plays no sound, so nothing needs excluding.
    #expect(configuration.capturesAudio)
    #expect(!configuration.excludesCurrentProcessAudio)
    #expect(configuration.sampleRate == 16_000)
    #expect(configuration.channelCount == 1)
}
