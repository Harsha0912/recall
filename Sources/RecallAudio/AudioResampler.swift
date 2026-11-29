import AVFoundation

/// Turns audio in whatever format a device gives (often 48 kHz stereo) into
/// the 16 kHz mono `Float` samples that chunking and transcription use.
///
/// It wraps `AVAudioConverter`, which filters properly instead of just
/// dropping samples. Make one per input format and feed it buffers in order:
/// the converter keeps a little audio between calls so the joins are clean.
/// Only one thread may use an instance at a time (each input calls it from
/// its own audio queue), which is why it is marked `@unchecked Sendable`.
final class AudioResampler: @unchecked Sendable {
    let inputFormat: AVAudioFormat
    /// 16 kHz, one channel, 32-bit float.
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter

    init(from inputFormat: AVAudioFormat) throws {
        guard
            let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(AudioChunk.transcriptionSampleRate),
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        else {
            throw AudioInputError.unsupportedFormat("\(inputFormat)")
        }
        // Mix every channel into one instead of keeping only the first.
        converter.downmix = true
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        self.converter = converter
    }

    /// The buffer's audio at 16 kHz mono. Can be a few samples shorter or
    /// longer than an exact third of a 48 kHz buffer; it evens out over time.
    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard buffer.frameLength > 0,
            let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity)
        else {
            return []
        }
        let feeder = OneBufferFeeder(buffer)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            feeder.next(inputStatus)
        }
        guard status != .error, let channel = output.floatChannelData?[0] else {
            return []
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}

/// Hands the converter one buffer, then says "no more for now", which tells
/// it to keep its state for the next call instead of ending the stream.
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
