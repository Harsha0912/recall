import AVFoundation

/// Compresses 16 kHz mono samples into an AAC `.m4a` file.
///
/// AAC is built into macOS, so there is no extra library, and every Mac
/// player, AVFoundation and ffmpeg can open the result. At 24 kbps a minute
/// of speech is about 180 KB, against 3.8 MB as raw 16 kHz floats.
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
        // AVAudioFile finishes the file when it is released, and on macOS 14
        // there is no close(). The autorelease pool makes sure the release
        // happens before this function returns and the file is encrypted.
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
