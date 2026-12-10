import Foundation

/// How loud a piece of audio is, to tell real silence from speech the
/// engine failed to hear.
///
/// bench/ found that Parakeet v3 sometimes returns no text for a chunk that
/// has speech, with no error. Audio this loud with no text is treated as a
/// failure and kept for a retry, instead of being marked done.
public enum AudioLevel {
    /// Root mean square level above which a chunk counts as having sound.
    /// 0.01 is -40 dB below full scale: quiet speech is louder, while a
    /// quiet room on a laptop mic is usually around -50 to -60 dB.
    public static let soundThreshold: Float = 0.01

    /// The root mean square of `samples`, from 0 (silence) up to 1.
    public static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumOfSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sumOfSquares / Float(samples.count)).squareRoot()
    }

    public static func hasSound(_ samples: [Float]) -> Bool {
        rms(samples) > soundThreshold
    }
}
