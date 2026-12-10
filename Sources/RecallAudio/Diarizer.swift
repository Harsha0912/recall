import Foundation

/// One speaker's turn inside a chunk, with times relative to the chunk.
public struct SpeakerTurn: Equatable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    /// A label such as "speaker 1". The same voice must get the same label
    /// in later chunks; keeping that promise is the diarizer's job.
    public var speakerID: String

    public init(start: TimeInterval, end: TimeInterval, speakerID: String) {
        self.start = start
        self.end = end
        self.speakerID = speakerID
    }
}

/// Works out who spoke when in a chunk, so transcript segments can get a
/// speaker label. Only open models with no login (DECISIONS.md).
public protocol Diarizer: Sendable {
    /// Loads the model. Calling it again does nothing.
    func prepare() async throws

    /// Speaker turns for one chunk of 16 kHz mono samples, in time order.
    func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn]
}
