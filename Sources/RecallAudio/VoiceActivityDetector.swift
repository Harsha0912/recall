import Foundation

/// Decides whether one short frame of audio holds speech.
///
/// `AudioChunker` asks this for every 30 ms frame, only to find a pause to
/// cut at. It never throws audio away because of the answer: in the speech
/// benchmark, removing "non-speech" audio lost quiet and overlapped words.
/// The real detector is `EnergyVoiceDetector`. Tests use a fixed-threshold
/// fake so chunking tests are exact. A model such as Silero could replace
/// the energy one later without touching the chunker.
public protocol VoiceActivityDetector: Sendable {
    /// `frame` is 16 kHz mono samples in -1...1. Detectors may keep state
    /// between frames, such as a running noise level, so this is `mutating`.
    mutating func isSpeech(_ frame: [Float]) -> Bool
}

extension Array where Element == Float {
    /// The loudness of these samples in decibels below full scale (dBFS).
    /// Full-scale noise is about 0, silence is very negative.
    var decibels: Float {
        guard !isEmpty else { return -120 }
        var sumOfSquares: Float = 0
        for sample in self {
            sumOfSquares += sample * sample
        }
        let rms = (sumOfSquares / Float(count)).squareRoot()
        return 20 * log10(Swift.max(rms, 1e-6))
    }
}
