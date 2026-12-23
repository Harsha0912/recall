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

enum VoiceInput: CaseIterable {
    case first, last, all

    func hears(_ input: Int, of inputs: Int) -> Bool {
        switch self {
        case .first: input == 0
        case .last: input == inputs - 1
        case .all: true
        }
    }
}

private func numberedFormat(
    inputs: UInt32,
    interleaved: Bool = false,
    rate: Double = 48_000
) throws -> AVAudioFormat {
    let layout = try #require(
        AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | inputs)
    )
    return AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: rate,
        interleaved: interleaved,
        channelLayout: layout
    )
}

private func pieces(
    of tone: [Float],
    in format: AVAudioFormat,
    hears: (Int) -> Bool
) throws -> [AVAudioPCMBuffer] {
    let piece = 4_800
    return try stride(from: 0, to: tone.count, by: piece).map { offset in
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(piece))
        )
        buffer.frameLength = AVAudioFrameCount(piece)
        let channels = try #require(buffer.floatChannelData)
        for channel in 0..<Int(format.channelCount) {
            for frame in 0..<piece {
                channels[channel][frame * buffer.stride] =
                    hears(channel) ? tone[offset + frame] : 0
            }
        }
        return buffer
    }
}

@Test(arguments: [1, 2, 3, 4, 9] as [UInt32], VoiceInput.allCases)
func resamplerKeepsAVoiceOnNumberedInputs(inputs: UInt32, voice: VoiceInput) throws {
    let tone = TestAudio.tone(seconds: 1, frequency: 440, rate: 48_000)
    for interleaved in [false, true] {
        let format = try numberedFormat(inputs: inputs, interleaved: interleaved)
        let resampler = try AudioResampler(from: format)
        #expect(resampler.inputFormat == format)

        let output = try pieces(of: tone, in: format) { voice.hears($0, of: Int(inputs)) }
            .flatMap { resampler.convert($0) }

        #expect(abs(output.count - 16_000) < 400)
        let seconds = Double(output.count) / 16_000
        #expect(abs(Double(upwardCrossings(output)) / seconds - 440) < 3)
        #expect((0.25...1.1).contains(output.map(abs).max() ?? 0))
    }
}

@Test func resamplerMakesQuietNumberedInputsLouder() throws {
    let format = try numberedFormat(inputs: 3)
    let tone = TestAudio.tone(seconds: 1, frequency: 440, level: 0.001, rate: 48_000)
    let resampler = try AudioResampler(from: format, gain: 10)

    let output = try pieces(of: tone, in: format, hears: { _ in true })
        .flatMap { resampler.convert($0) }

    #expect((0.025...0.035).contains(output.map(abs).max() ?? 0))
}

@Test(arguments: [2, 3, 4, 9] as [UInt32], [false, true])
func resamplerAddsUpTheVoicesOfAllNumberedInputs(inputs: UInt32, interleaved: Bool) throws {
    let format = try numberedFormat(inputs: inputs, interleaved: interleaved)
    let tone = TestAudio.tone(seconds: 1, frequency: 440, level: 0.05, rate: 48_000)
    let resampler = try AudioResampler(from: format)

    let output = try pieces(of: tone, in: format, hears: { _ in true })
        .flatMap { resampler.convert($0) }

    let expected = 0.05 * Float(inputs)
    #expect(abs((output.map(abs).max() ?? 0) - expected) < 0.05 * expected)
}

@Test func resamplerRefusesABufferWithOtherChannelsOrAnotherRate() throws {
    let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let slower = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
    let three = try numberedFormat(inputs: 3)
    let threeSlower = try numberedFormat(inputs: 3, rate: 44_100)
    let six = try numberedFormat(inputs: 6)
    let tone = TestAudio.tone(seconds: 0.1, frequency: 440, rate: 48_000)
    for (announced, others) in [
        (mono, [three, stereo, slower]), (stereo, [mono, three]),
        (three, [mono, stereo, six, threeSlower]),
    ] {
        let resampler = try AudioResampler(from: announced)
        for other in others {
            for buffer in try pieces(of: tone, in: other, hears: { _ in true }) {
                #expect(!resampler.fits(buffer))
                #expect(resampler.convertedSamples(buffer) == nil)
            }
        }
        for buffer in try pieces(of: tone, in: announced, hears: { _ in true }) {
            #expect(resampler.fits(buffer))
            #expect(resampler.convertedSamples(buffer)?.isEmpty == false)
        }
    }
}

@Test func onlyALastingMisfitRestartsTheMicrophone() {
    var odd = MicrophoneMisfits()
    #expect(odd.next(fits: false) == .report)
    for _ in 0..<50 {
        #expect(odd.next(fits: true) == nil)
        #expect(odd.next(fits: false) == nil)
    }

    var lasting = MicrophoneMisfits()
    let steps = (0..<30).map { _ in lasting.next(fits: false) }
    #expect(steps.first == .report)
    #expect(steps.firstIndex(of: .restart) == 9)
    #expect(steps.filter { $0 == .restart }.count == 1)
}

@Test func resamplerAddsUpNumberedInputsInEitherOrderInMemory() throws {
    let resampler = try AudioResampler(from: numberedFormat(inputs: 4))
    let tone = TestAudio.tone(seconds: 1, frequency: 440, level: 0.05, rate: 48_000)
    let output = try pieces(
        of: tone,
        in: numberedFormat(inputs: 4, interleaved: true),
        hears: { _ in true }
    ).flatMap { resampler.convert($0) }
    #expect((0.18...0.22).contains(output.map(abs).max() ?? 0))
}

private func describedFormat(_ labels: [AudioChannelLabel]) throws -> AVAudioFormat {
    let count =
        MemoryLayout<AudioChannelLayout>.size
        + (labels.count - 1) * MemoryLayout<AudioChannelDescription>.stride
    let bytes = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16)
    defer { bytes.deallocate() }
    bytes.initializeMemory(as: UInt8.self, repeating: 0, count: count)
    let layout = bytes.bindMemory(to: AudioChannelLayout.self, capacity: 1)
    layout.pointee.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
    layout.pointee.mNumberChannelDescriptions = UInt32(labels.count)
    let first = try #require(MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions))
    for (index, label) in labels.enumerated() {
        bytes.storeBytes(
            of: label,
            toByteOffset: first + index * MemoryLayout<AudioChannelDescription>.stride,
            as: AudioChannelLabel.self
        )
    }
    return AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 48_000,
        interleaved: false,
        channelLayout: AVAudioChannelLayout(layout: layout)
    )
}

private func expectTheConvertersOwnSound(_ format: AVAudioFormat) throws {
    let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let converter = try #require(AVAudioConverter(from: format, to: mono))
    converter.downmix = true
    converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
    let resampler = try AudioResampler(from: format)
    let tone = TestAudio.tone(seconds: 1, frequency: 440, rate: 48_000)

    for buffer in try pieces(of: tone, in: format, hears: { $0 == 0 }) {
        let expected = try #require(AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 1_664))
        nonisolated(unsafe) var input: AVAudioPCMBuffer? = buffer
        converter.convert(to: expected, error: nil) { _, status in
            defer { input = nil }
            status.pointee = input == nil ? .noDataNow : .haveData
            return input
        }
        let samples = try #require(expected.floatChannelData?[0])
        let sound = Array(UnsafeBufferPointer(start: samples, count: Int(expected.frameLength)))
        #expect(resampler.convert(buffer) == sound)
        #expect((sound.map(abs).max() ?? 0) > 0.01)
    }
}

@Test(arguments: [1, 2] as [AVAudioChannelCount])
func resamplerLeavesMonoAndOrdinaryStereoToTheConverter(channels: AVAudioChannelCount) throws {
    try expectTheConvertersOwnSound(
        try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: channels))
    )
}

@Test(arguments: [
    kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_StereoHeadphones,
    kAudioChannelLayoutTag_Binaural, kAudioChannelLayoutTag_Quadraphonic,
    kAudioChannelLayoutTag_MPEG_5_1_A,
])
func resamplerLeavesNamedChannelsToTheConverter(tag: AudioChannelLayoutTag) throws {
    try expectTheConvertersOwnSound(
        AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            interleaved: false,
            channelLayout: try #require(AVAudioChannelLayout(layoutTag: tag))
        )
    )
}

@Test func resamplerReadsTheNamesOfDescribedChannels() throws {
    try expectTheConvertersOwnSound(
        try describedFormat([kAudioChannelLabel_Left, kAudioChannelLabel_Right])
    )
    let numbered = try describedFormat([
        kAudioChannelLabel_Discrete_0, kAudioChannelLabel_Discrete_1, kAudioChannelLabel_Discrete_2,
    ])
    let resampler = try AudioResampler(from: numbered)
    let tone = TestAudio.tone(seconds: 1, frequency: 440, rate: 48_000)

    let output = try pieces(of: tone, in: numbered) { $0 == 1 }
        .flatMap { resampler.convert($0) }

    #expect((0.25...0.35).contains(output.map(abs).max() ?? 0))
}

@Test func resamplerKeepsAVoiceOnChannelsWithoutNames() throws {
    let unnamed = try describedFormat(Array(repeating: kAudioChannelLabel_Unknown, count: 3))
    let resampler = try AudioResampler(from: unnamed)
    let tone = TestAudio.tone(seconds: 1, frequency: 440, rate: 48_000)

    let output = try pieces(of: tone, in: unnamed) { $0 == 1 }
        .flatMap { resampler.convert($0) }

    #expect((0.25...0.35).contains(output.map(abs).max() ?? 0))
}

private func levelDuringACall(_ decibels: Float, gain: Float) throws -> Float {
    let format = try numberedFormat(inputs: 3)
    let tone = TestAudio.tone(
        seconds: 1,
        frequency: 440,
        level: Float(2).squareRoot() * pow(10, decibels / 20),
        rate: 48_000
    )
    let resampler = try AudioResampler(from: format, gain: gain)
    return try pieces(of: tone, in: format, hears: { _ in true })
        .flatMap { resampler.convert($0) }
        .decibels
}

@Test func onlyNumberedInputsAreMadeLouder() throws {
    #expect(try AudioResampler(from: numberedFormat(inputs: 3), gain: 10).gain == 10)
    let named = try describedFormat([
        kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
    ])
    #expect(try AudioResampler(from: named, gain: 10).gain == 1)
    let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    #expect(try AudioResampler(from: mono, gain: 10).gain == 1)
}

@Test func aReportedVoiceNeedsTheGainToPassTheSilenceLimitAndAQuietRoomStaysBelowIt() throws {
    let limit = try #require(ChunkingRules.standard.silenceGate)
    for voice in [-59, -67, -69] as [Float] {
        #expect(try levelDuringACall(voice, gain: MicrophoneDevice.callGain) > limit + 3)
    }
    #expect(try levelDuringACall(-67, gain: 1) < limit)
    #expect(try levelDuringACall(-79, gain: MicrophoneDevice.callGain) < limit - 4)
    #expect(try levelDuringACall(-75, gain: MicrophoneDevice.callGain) < limit)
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
