import Foundation

public struct EnergyVoiceDetector: VoiceActivityDetector {
    public var margin: Float = 10
    public var quietest: Float = -55
    public var floorRise: Float = 0.1

    private var noiseFloor: Float?

    public init() {}

    public mutating func isSpeech(_ frame: [Float]) -> Bool {
        let level = frame.decibels
        let floor = noiseFloor ?? level
        noiseFloor = min(level, floor + floorRise)
        return level > quietest && level > floor + margin
    }
}
