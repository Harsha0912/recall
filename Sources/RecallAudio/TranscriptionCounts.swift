/// What a `TranscriptionPipeline` has done since it started.
public struct TranscriptionCounts: Equatable, Sendable {
    /// Live chunks transcribed and saved.
    public var transcribed = 0
    /// Live chunks left on disk because the queue was full.
    public var deferred = 0
    /// Saved audio segments transcribed by the catch-up.
    public var caughtUp = 0
    /// Chunks or segments that failed. The last reason is in `lastError`.
    public var failed = 0
    public var lastError: String?

    public init() {}

    /// Both streams' counts together. The last error is `other`'s if it has one.
    func adding(_ other: TranscriptionCounts) -> TranscriptionCounts {
        var sum = self
        sum.transcribed += other.transcribed
        sum.deferred += other.deferred
        sum.caughtUp += other.caughtUp
        sum.failed += other.failed
        sum.lastError = other.lastError ?? lastError
        return sum
    }
}
