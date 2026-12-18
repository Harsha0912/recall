import Foundation
import RecallCore
import RecallStorage

@testable import RecallAudio

enum TestAudio {
    static let rate = Double(AudioChunk.transcriptionSampleRate)

    static func tone(
        seconds: Double,
        frequency: Double = 440,
        level: Float = 0.3,
        rate: Double = rate
    ) -> [Float] {
        (0..<Int(seconds * rate)).map { index in
            level * Float(sin(2 * .pi * frequency * Double(index) / rate))
        }
    }

    static func silence(seconds: Double) -> [Float] {
        Array(repeating: 0, count: Int(seconds * rate))
    }

    static func noise(seconds: Double, level: Float = 0.01) -> [Float] {
        var generator = SeededGenerator(seed: 42)
        return (0..<Int(seconds * rate)).map { _ in
            level * Float.random(in: -1...1, using: &generator)
        }
    }

    static func syllables(seconds: Double) -> [Float] {
        let tone = tone(seconds: seconds, frequency: 220, level: 0.2)
        let background = noise(seconds: seconds)
        return tone.indices.map { index in
            let syllable = Int(Double(index) / rate * 8) % 2 == 0
            return (syllable ? tone[index] : 0) + background[index]
        }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

struct ThresholdDetector: VoiceActivityDetector {
    var threshold: Float = -40

    mutating func isSpeech(_ frame: ArraySlice<Float>, decibels: Float) -> Bool {
        decibels > threshold
    }
}

func makeTestContext() throws -> CaptureContext {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-audio-tests", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let database = try RecallDatabase(
        databaseURL: folder.appendingPathComponent("recall.db"),
        keyStore: InMemoryKeyStore()
    )
    let key = DatabaseKey.random()
    return CaptureContext(
        config: RecallConfig(dataDirectory: folder),
        hardware: .light,
        database: database,
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: key,
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    )
}
