import Foundation

public enum AudioLevel {
    public static let soundThreshold: Float = 0.01

    public static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumOfSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sumOfSquares / Float(samples.count)).squareRoot()
    }

    static func recordedLevel(_ samples: [Float]) -> Float {
        let average = rms(samples)
        let window = AudioChunk.transcriptionSampleRate
        guard average <= soundThreshold, samples.count > window else { return average }
        var energy = 0.0
        var peak = 0.0
        for index in samples.indices {
            let next = Double(samples[index])
            energy += next * next
            if index >= window {
                let previous = Double(samples[index - window])
                energy -= previous * previous
            }
            peak = max(peak, energy)
        }
        return max(average, Float((peak / Double(window)).squareRoot()))
    }

    public static func hasSound(_ samples: [Float]) -> Bool {
        rms(samples) > soundThreshold
    }
}
