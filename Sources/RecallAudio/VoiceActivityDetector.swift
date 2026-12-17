import Foundation

public protocol VoiceActivityDetector: Sendable {
    mutating func isSpeech(_ frame: ArraySlice<Float>, decibels: Float) -> Bool
}

extension VoiceActivityDetector {
    public mutating func isSpeech(_ frame: [Float]) -> Bool {
        isSpeech(frame[...], decibels: frame.decibels)
    }
}

extension RandomAccessCollection where Element == Float {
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
