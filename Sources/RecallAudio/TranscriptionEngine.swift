import Foundation
import RecallCore

/// One stretch of speech, with times in seconds from the start of the chunk
/// it came from (not absolute times). Add `AudioChunk.startedAt` to get
/// the wall-clock time before saving a `TranscriptRecord`.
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

/// Turns one chunk of audio into text. There is one light and one heavy
/// implementation, and the rest of the app only talks to this protocol.
///
/// Engines run models, so CI never builds a real one. Tests use a fake that
/// returns fixed segments.
public protocol TranscriptionEngine: Sendable {
    /// Which tier this engine was built for.
    var tier: HardwareTier { get }

    /// Loads the model. Slow the first time (it may compile or download), so
    /// the app calls it once in the background before the first chunk.
    /// Calling it again does nothing.
    func prepare() async throws

    /// Transcribes one chunk of mono audio at `AudioChunk.transcriptionSampleRate`
    /// (16 kHz), with samples in -1...1. Returns segments in time order with
    /// times relative to the chunk. Silence returns an empty list.
    func transcribe(samples: [Float]) async throws -> [TranscriptSegment]
}
