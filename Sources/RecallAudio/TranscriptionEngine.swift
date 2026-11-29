import Foundation
import RecallCore

// Milestone 2 fills this module with microphone and system audio capture,
// speech-to-text and speaker labels. For now it only defines the shapes other
// code will build on.

/// One stretch of speech with its time range inside the audio clip.
public struct TranscriptSegment: Equatable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String

    public init(start: TimeInterval, end: TimeInterval, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Turns audio into text. There is one light and one heavy implementation,
/// and the rest of the app only talks to this protocol.
public protocol TranscriptionEngine {
    /// Which tier this engine was built for.
    var tier: HardwareTier { get }

    /// Transcribes mono audio samples in the range -1...1.
    func transcribe(samples: [Float], sampleRate: Int) async throws -> [TranscriptSegment]
}
