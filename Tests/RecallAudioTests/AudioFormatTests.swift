import AVFoundation
import Foundation
import Testing

@testable import RecallAudio

private func upwardCrossings(_ samples: [Float]) -> Int {
    zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
}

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

    var output: [Float] = []
    let piece = 4_800
    for offset in stride(from: 0, to: tone.count, by: piece) {
        let part = try stereoBuffer(Array(tone[offset..<offset + piece]), rate: 48_000)
        output += resampler.convert(part)
    }

    #expect(abs(output.count - 16_000) < 400)
    let seconds = Double(output.count) / 16_000
    #expect(abs(Double(upwardCrossings(output)) / seconds - 440) < 3)
    #expect((0.2...0.45).contains(output.map(abs).max() ?? 0))
}

private func resampledFrom96k(frequency: Double) throws -> [Float] {
    let tone = TestAudio.tone(seconds: 1, frequency: frequency, rate: 96_000)
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 96_000, channels: 2))
    let resampler = try AudioResampler(from: format)
    var output: [Float] = []
    let piece = 4_096
    for offset in stride(from: 0, to: tone.count - piece, by: piece) {
        let part = try stereoBuffer(Array(tone[offset..<offset + piece]), rate: 96_000)
        output += resampler.convert(part)
    }
    return output
}

@Test func resamplerKeepsSpeechBandFrom96kMic() throws {
    let output = try resampledFrom96k(frequency: 3_000)

    let seconds = Double(output.count) / 16_000
    #expect(abs(seconds - 94_208.0 / 96_000) < 0.02)
    #expect(abs(Double(upwardCrossings(output)) / seconds - 3_000) < 60)
    #expect((0.2...0.45).contains(output.map(abs).max() ?? 0))
}

@Test func resamplerFiltersToneAbove8kFrom96kMic() throws {
    let output = try resampledFrom96k(frequency: 12_000)

    #expect((output.dropFirst(160).map(abs).max() ?? 1) < 0.03)
}

@Test func aacFileIsSmallMonoAnd16k() throws {
    let data = try AACFile.encode(TestAudio.syllables(seconds: 10))
    let player = try AVAudioPlayer(data: data)
    #expect(player.format.sampleRate == 16_000)
    #expect(player.numberOfChannels == 1)
    #expect(abs(player.duration - 10) < 0.2)
    #expect(data.count < 60_000)
}

func writeWAVFixture(to url: URL) throws {
    let rate = 44_100.0
    let mono = TestAudio.syllables(seconds: 6)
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

    #expect(configuration.capturesAudio)
    #expect(!configuration.excludesCurrentProcessAudio)
    #expect(configuration.sampleRate == 16_000)
    #expect(configuration.channelCount == 1)
}

@Test(arguments: ["wav", "caf"], [16_000, 16_384, 111_617])
func audioFileReaderPreservesPCMEndMarker(ext: String, frames: Int) throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(UUID().uuidString).\(ext)")
    defer { try? FileManager.default.removeItem(at: url) }
    try autoreleasepool {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        )
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData?[0])
        samples.update(repeating: 0, count: frames)
        samples[0] = -0.5
        samples[frames - 1] = 0.75
        try file.write(from: buffer)
    }
    let decoded = try AudioFileReader.samples(from: url)
    #expect(decoded.count == frames)
    #expect(decoded.first == -0.5)
    #expect(decoded.last == 0.75)
}

@Test func audioFileReaderResamplesStereoThroughTheEnd() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    try autoreleasepool {
        let tone = TestAudio.tone(seconds: 1, frequency: 440, rate: 48_000)
        let buffer = try stereoBuffer(tone, rate: 48_000)
        let channels = try #require(buffer.floatChannelData)
        channels[0][47_999] = 0.5
        channels[1][47_999] = -0.75
        var settings = buffer.format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer)
    }
    let file = try AVAudioFile(forReading: url)
    let buffer = try #require(
        AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000)
    )
    try file.read(into: buffer, frameCount: 512)
    try #require(buffer.frameLength == 512)
    try AudioFileReader.readRemainingFrames(file, into: buffer)
    try #require(buffer.frameLength == 48_000)
    let channels = try #require(buffer.floatChannelData)
    #expect(channels[0][47_999] == 0.5)
    #expect(channels[1][47_999] == -0.75)

    let decoded = try AudioFileReader.samples(from: url)
    #expect(abs(decoded.count - 16_000) <= 1)
    #expect(decoded.suffix(100).contains { abs($0) > 0.1 })
}

@Test func audioFileReaderKeepsTheFinalAACTone() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(UUID().uuidString).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    let samples = TestAudio.silence(seconds: 0.75) + TestAudio.tone(seconds: 0.25)
    try autoreleasepool {
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: AudioChunk.transcriptionSampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 24_000,
            ]
        )
        let count = AVAudioFrameCount(samples.count)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count)
        )
        let channel = try #require(buffer.floatChannelData?[0])
        channel.update(from: samples, count: samples.count)
        buffer.frameLength = count
        try file.write(from: buffer)
    }
    let recovered = try AACFile.decode(Data(contentsOf: url))
    #expect(recovered.count == samples.count)
    #expect(recovered.suffix(512).contains { abs($0) > 0.1 })
    let decoded = try AudioFileReader.samples(from: url)
    #expect(decoded.count == samples.count)
    #expect(decoded.prefix(8_000).allSatisfy { abs($0) < 0.05 })
    #expect(decoded.suffix(512).contains { abs($0) > 0.1 })
}

@Test func inMemoryAACPreservesTheLastPartialPacket() throws {
    let samples = TestAudio.silence(seconds: 0.5) + TestAudio.tone(seconds: 0.5).dropLast(7)
    let decoded = try AACFile.decode(AACFile.encode(samples))
    #expect(decoded.count == samples.count)
    #expect(decoded.prefix(7_500).allSatisfy { abs($0) < 0.05 })
    #expect(decoded.suffix(256).contains { abs($0) > 0.1 })
}

@Test func inMemoryAACRejectsEmptyOrCorruptClips() {
    #expect(throws: (any Error).self) { try AACFile.encode([]) }
    #expect(throws: (any Error).self) { try AACFile.decode(Data([0, 1, 2, 3])) }
}
