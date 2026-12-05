import AVFoundation
import Foundation
import RecallAudio
import RecallCore

enum AudioBench {
    static func samples(seconds: Double, rate: Double, speaking: Bool) -> [Float] {
        var random = SeededRandom(state: 5)
        let count = Int(seconds * rate)
        var out = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let noise = (Float(random.next() % 1_000) / 1_000 - 0.5) * 0.002
            let time = Double(index) / rate
            let voice =
                speaking && Int(time * 2) % 3 != 0 ? Float(sin(time * 2 * .pi * 220)) * 0.1 : 0
            out[index] = noise + voice
        }
        return out
    }

    static func run() throws {
        print("== Audio (one stream)")
        let rate = Double(AudioChunk.transcriptionSampleRate)
        let piece = 1_365
        for seconds in [30.0, 60.0] {
            let input = samples(seconds: seconds, rate: rate, speaking: true)
            let pieces = stride(from: 0, to: input.count, by: piece).map {
                Array(input[$0..<min($0 + piece, input.count)])
            }
            var chunks = 0
            let result = measure(
                "AudioChunker.append, \(Int(seconds)) s of audio in 85 ms pieces",
                calls: 3,
                warmup: 1
            ) {
                var chunker = AudioChunker(stream: .mic)
                var date = Date()
                for samples in pieces {
                    chunks += chunker.append(samples, startingAt: date).count
                    date = date.addingTimeInterval(Double(samples.count) / rate)
                }
            }
            report(result, every: nil)
            print(
                String(
                    format: "  = %.3f ms cpu per second of audio, %.3f %% of a core",
                    result.cpuMilliseconds / seconds,
                    result.cpuMilliseconds / seconds / 10
                )
            )
        }

        guard
            let micFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                channels: 1,
                interleaved: false
            ),
            let outFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: rate,
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: micFormat, to: outFormat),
            let buffer = AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: 4_096)
        else { return }
        buffer.frameLength = 4_096
        let source = samples(seconds: 4_096 / 48_000, rate: 48_000, speaking: true)
        if let channel = buffer.floatChannelData?[0] {
            for index in 0..<4_096 { channel[index] = source[index] }
        }
        report(
            measure("AVAudioConverter 48 kHz -> 16 kHz, 4,096 frames", calls: 200) {
                guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 1_500)
                else { return }
                var given = false
                var error: NSError?
                _ = converter.convert(to: output, error: &error) { _, status in
                    if given {
                        status.pointee = .noDataNow
                        return nil
                    }
                    given = true
                    status.pointee = .haveData
                    return buffer
                }
                _ = Array(
                    UnsafeBufferPointer(
                        start: output.floatChannelData?[0],
                        count: Int(output.frameLength)
                    )
                )
            },
            every: 4_096 / 48_000
        )

        let chunk = samples(seconds: 30, rate: rate, speaking: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "recall-bench-\(UUID().uuidString)"
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        report(
            try measure("AAC 24 kbps write of a 30 s chunk", calls: 5) {
                let url = folder.appendingPathComponent("\(UUID().uuidString).m4a")
                try autoreleasepool {
                    let file = try AVAudioFile(
                        forWriting: url,
                        settings: [
                            AVFormatIDKey: kAudioFormatMPEG4AAC,
                            AVSampleRateKey: AudioChunk.transcriptionSampleRate,
                            AVNumberOfChannelsKey: 1,
                            AVEncoderBitRateKey: 24_000,
                        ],
                        commonFormat: .pcmFormatFloat32,
                        interleaved: false
                    )
                    guard
                        let pcm = AVAudioPCMBuffer(
                            pcmFormat: file.processingFormat,
                            frameCapacity: AVAudioFrameCount(chunk.count)
                        )
                    else { return }
                    for index in chunk.indices { pcm.floatChannelData?[0][index] = chunk[index] }
                    pcm.frameLength = AVAudioFrameCount(chunk.count)
                    try file.write(from: pcm)
                }
                try FileManager.default.removeItem(at: url)
            },
            every: 30
        )
        let quiet = samples(seconds: 30, rate: rate, speaking: false)
        var chunker = AudioChunker(stream: .mic)
        let kept =
            chunker.append(quiet, startingAt: Date()).count + (chunker.finish() == nil ? 0 : 1)
        print("  30 s of room noise at about -60 dBFS: \(kept) chunk(s) kept by the silence gate")
    }
}
