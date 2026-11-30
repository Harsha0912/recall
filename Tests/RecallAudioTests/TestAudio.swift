import Foundation
import RecallCore
import RecallStorage

@testable import RecallAudio

/// Generated sounds for tests, all 16 kHz mono unless a rate is given.
enum TestAudio {
    static let rate = Double(AudioChunk.transcriptionSampleRate)

    /// A steady tone. Loud enough that every detector calls it speech.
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

    /// Quiet white noise, like a fan. Seeded so every run is the same.
    static func noise(seconds: Double, level: Float = 0.01) -> [Float] {
        var generator = SeededGenerator(seed: 42)
        return (0..<Int(seconds * rate)).map { _ in
            level * Float.random(in: -1...1, using: &generator)
        }
    }

    /// Speech-like sound: a tone switched on and off four times a second,
    /// the rhythm of syllables, on top of `noise`.
    static func syllables(seconds: Double) -> [Float] {
        let tone = tone(seconds: seconds, frequency: 220, level: 0.2)
        let background = noise(seconds: seconds)
        return tone.indices.map { index in
            let syllable = Int(Double(index) / rate * 8) % 2 == 0
            return (syllable ? tone[index] : 0) + background[index]
        }
    }
}

/// A tiny repeatable random number generator (xorshift).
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

/// The test detector: speech is anything louder than a fixed level. Unlike
/// `EnergyVoiceDetector` it does not adapt, so chunking tests are exact.
struct ThresholdDetector: VoiceActivityDetector {
    var threshold: Float = -40

    mutating func isSpeech(_ frame: [Float]) -> Bool {
        frame.decibels > threshold
    }
}

/// Gives every test its own data folder, database and media key in memory.
/// The folders share one parent in the temp folder, so a person can clear
/// them all at once.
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
