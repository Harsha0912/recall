import AVFoundation

final class AudioResampler: @unchecked Sendable {
    let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let summedFormat: AVAudioFormat?
    private let converter: AVAudioConverter
    let gain: Float

    init(from inputFormat: AVAudioFormat, gain: Float = 1) throws {
        let summedFormat =
            Self.hasNumberedChannels(inputFormat)
            ? AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1) : nil
        guard
            let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(AudioChunk.transcriptionSampleRate),
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: summedFormat ?? inputFormat, to: outputFormat)
        else {
            throw AudioInputError.unsupportedFormat("\(inputFormat)")
        }
        converter.downmix = true
        converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        self.summedFormat = summedFormat
        self.converter = converter
        self.gain = summedFormat == nil ? 1 : gain
    }

    private static func hasNumberedChannels(_ format: AVAudioFormat) -> Bool {
        guard format.channelCount > 1, format.commonFormat == .pcmFormatFloat32,
            let layout = format.channelLayout
        else { return false }
        var tag = layout.layoutTag
        if tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            tag = namedLayout(layout) ?? kAudioChannelLayoutTag_Unknown
        }
        let family = tag & 0xFFFF_0000
        return family == kAudioChannelLayoutTag_DiscreteInOrder
            || family == kAudioChannelLayoutTag_Unknown
    }

    private static func namedLayout(_ layout: AVAudioChannelLayout) -> AudioChannelLayoutTag? {
        let descriptions = Int(layout.layout.pointee.mNumberChannelDescriptions)
        let length =
            MemoryLayout<AudioChannelLayout>.size
            + max(0, descriptions - 1) * MemoryLayout<AudioChannelDescription>.stride
        var tag = AudioChannelLayoutTag(0)
        var size = UInt32(MemoryLayout<AudioChannelLayoutTag>.size)
        let status = AudioFormatGetProperty(
            kAudioFormatProperty_TagForChannelLayout,
            UInt32(length),
            layout.layout,
            &size,
            &tag
        )
        return status == noErr ? tag : nil
    }

    private static func fits(_ format: AVAudioFormat, _ declared: AVAudioFormat) -> Bool {
        format.channelCount == declared.channelCount && format.sampleRate == declared.sampleRate
            && format.commonFormat == declared.commonFormat
            && format.isInterleaved == declared.isInterleaved
    }

    private static func sum(
        _ buffer: AVAudioPCMBuffer,
        declared: AVAudioFormat,
        as format: AVAudioFormat,
        gain: Float
    ) -> AVAudioPCMBuffer? {
        guard fits(buffer.format, declared), let channels = buffer.floatChannelData,
            let summed = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
            let samples = summed.floatChannelData?[0]
        else { return nil }
        summed.frameLength = buffer.frameLength
        let count = Int(declared.channelCount)
        let stride = buffer.stride
        for frame in 0..<Int(buffer.frameLength) {
            var total: Float = 0
            for channel in 0..<count {
                total += channels[channel][frame * stride]
            }
            samples[frame] = max(-1, min(1, total * gain))
        }
        return summed
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        convertedSamples(buffer) ?? []
    }

    func convertedSamples(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard buffer.frameLength > 0,
            let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity),
            let input = summedFormat.map({ format in
                Self.sum(buffer, declared: inputFormat, as: format, gain: gain)
            }) ?? buffer
        else {
            return nil
        }
        let feeder = OneBufferFeeder(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            feeder.next(inputStatus)
        }
        guard status != .error, let channel = output.floatChannelData?[0] else {
            return nil
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}

private final class OneBufferFeeder: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer else {
            status.pointee = .noDataNow
            return nil
        }
        self.buffer = nil
        status.pointee = .haveData
        return buffer
    }
}
