import Foundation

/// Calls a frame speech when it is clearly louder than the room's own
/// background noise.
///
/// It keeps a running estimate of the noise floor. The floor drops at once
/// when a frame is quieter than it, and creeps up about 3 dB a second
/// otherwise. A fan that starts humming 20 dB louder becomes the new
/// "silence" after about 6 seconds, while a person talking does not (speech
/// has short pauses that pull the floor back down). A frame is speech when
/// it is `margin` decibels above the floor and also above `quietest`, so a
/// silent room never counts as speech.
///
/// It cannot tell speech from music or a TV. That is fine for its only job
/// here, finding a pause to cut a chunk at. A wrong answer moves a cut by a
/// few seconds and never loses audio. DECISIONS.md explains why we did not
/// use a model.
public struct EnergyVoiceDetector: VoiceActivityDetector {
    /// How far above the noise floor a frame must be, in decibels.
    public var margin: Float = 10
    /// Frames quieter than this are never speech, in dBFS.
    public var quietest: Float = -55
    /// How fast the floor rises toward louder frames, in decibels per frame.
    /// 0.1 dB per 30 ms frame is about 3.3 dB per second.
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
