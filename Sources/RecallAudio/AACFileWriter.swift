import AVFoundation

enum AACFileWriter {
    static let fileExtension = "m4a"
    static let bitRate = 24_000

    static func write(_ samples: [Float], to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: AudioChunk.transcriptionSampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]
        try autoreleasepool {
            let file = try AVAudioFile(
                forWriting: url,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            let frameCount = AVAudioFrameCount(samples.count)
            guard
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: file.processingFormat,
                    frameCapacity: frameCount
                ),
                let channel = buffer.floatChannelData?[0]
            else {
                throw AudioInputError.unsupportedFormat("\(file.processingFormat)")
            }
            for index in samples.indices {
                channel[index] = samples[index]
            }
            buffer.frameLength = frameCount
            try file.write(from: buffer)
        }
    }
}
