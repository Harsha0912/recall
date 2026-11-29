import Foundation

/// The numbers `AudioChunker` cuts by.
///
/// Chunks are about 30 seconds long, because that scored best in the speech
/// benchmark (DECISIONS.md). The chunker cuts at a pause between 20 and 30
/// seconds so a word is not split, and at exactly 30 seconds if there is no
/// pause. It never removes audio from inside a chunk.
public struct ChunkingRules: Equatable, Sendable {
    /// The length of one frame the detector judges, in seconds. 30 ms is the
    /// usual size for voice detection.
    public var frameLength: TimeInterval = 0.03
    /// From this length on, a pause ends the chunk, in seconds.
    public var earliestCut: TimeInterval = 20
    /// A chunk never gets longer than this, even in the middle of a word.
    public var maximumLength: TimeInterval = 30
    /// This much quiet in a row counts as a pause to cut at, in seconds.
    public var pauseLength: TimeInterval = 0.3
    /// When recording stops, a last chunk shorter than this is not kept,
    /// in seconds. It holds part of a word at most, which no engine can
    /// transcribe, and each saved file costs about 24 KB of header.
    public var shortestFinalChunk: TimeInterval = 1
    /// A chunk whose loudest 30 ms frame is quieter than this (in dBFS) is
    /// plainly silent and is not kept. Quiet speech in a room measures
    /// around -45 dBFS and a silent room around -70, so -50 errs on the side
    /// of keeping audio. Nil keeps every chunk.
    public var silenceGate: Float? = -50

    public init() {}

    /// The rules Recall records with.
    public static let standard = ChunkingRules()
}
