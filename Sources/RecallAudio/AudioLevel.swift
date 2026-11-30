import Foundation

public enum AudioLevel {
    public static let soundThreshold: Float = 0.01

    public static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumOfSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sumOfSquares / Float(samples.count)).squareRoot()
    }

    public static func hasSound(_ samples: [Float]) -> Bool {
        rms(samples) > soundThreshold
    }
}
