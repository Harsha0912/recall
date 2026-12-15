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
            let frames = AVAudioFrameCount(exactly: max(file.length, 1)),
            let inputBuffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames)
        else {
            throw TranscriptionError.unreadableAudio(url.lastPathComponent)
        }
        try file.read(into: inputBuffer)
        try readRemainingFrames(file, into: inputBuffer)
        return try convert(inputBuffer, with: converter, to: output)
    }

    static func readRemainingFrames(_ file: AVAudioFile, into buffer: AVAudioPCMBuffer) throws {
        let capacity = min(buffer.frameCapacity - buffer.frameLength, 4_096)
        guard capacity > 0, buffer.frameLength > 0 else { return }
        guard
            !buffer.format.isInterleaved,
            let tail = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: capacity),
            let source = tail.floatChannelData, let destination = buffer.floatChannelData
        else { throw TranscriptionError.unreadableAudio(file.url.lastPathComponent) }

        while buffer.frameLength < buffer.frameCapacity {
            let count = min(capacity, buffer.frameCapacity - buffer.frameLength)
            try file.read(into: tail, frameCount: count)
            guard tail.frameLength > 0 else { break }
            for channel in 0..<Int(buffer.format.channelCount) {
                destination[channel].advanced(by: Int(buffer.frameLength))
                    .update(from: source[channel], count: Int(tail.frameLength))
            }
            buffer.frameLength += tail.frameLength
        }
    }

    private static func convert(
        _ inputBuffer: AVAudioPCMBuffer,
        with converter: AVAudioConverter,
        to output: AVAudioFormat
    ) throws -> [Float] {
        let ratio = output.sampleRate / inputBuffer.format.sampleRate
        let frames = (Double(inputBuffer.frameLength) * ratio).rounded(.down)
        guard
            let capacity = AVAudioFrameCount(exactly: frames + 1_024),
            let outputBuffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity)
        else {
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
