import AVFoundation
import Foundation

public enum AudioFileReader {
    public static func samples(from url: URL) throws -> [Float] {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw TranscriptionError.unreadableAudio(url.lastPathComponent)
        }
        let input = file.processingFormat
        guard
            let output = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(AudioChunk.transcriptionSampleRate),
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: input, to: output),
            let inputBuffer = AVAudioPCMBuffer(
                pcmFormat: input,
                frameCapacity: AVAudioFrameCount(max(file.length, 1))
            )
        else {
            throw TranscriptionError.unreadableAudio(url.lastPathComponent)
        }
        try file.read(into: inputBuffer)
        return try convert(inputBuffer, with: converter, to: output)
    }

    private static func convert(
        _ inputBuffer: AVAudioPCMBuffer,
        with converter: AVAudioConverter,
        to output: AVAudioFormat
    ) throws -> [Float] {
        let ratio = output.sampleRate / inputBuffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(inputBuffer.frameLength) * ratio) + 1_024
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else {
            throw TranscriptionError.unreadableAudio("conversion buffer")
        }
        nonisolated(unsafe) let input = inputBuffer
        nonisolated(unsafe) var handedOver = false
        var conversionError: NSError?
        let inputBlock: AVAudioConverterInputBlock = { _, inputStatus in
            if handedOver {
                inputStatus.pointee = .endOfStream
                return nil
            }
            handedOver = true
            inputStatus.pointee = .haveData
            return input
        }
        let status = converter.convert(
            to: outputBuffer,
            error: &conversionError,
            withInputFrom: inputBlock
        )
        if status == .error {
            throw TranscriptionError.unreadableAudio(conversionError?.localizedDescription ?? "")
        }
        guard let channel = outputBuffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(outputBuffer.frameLength)))
    }
}
