/// What a `TranscriptionPipeline` has done since it started.
public struct TranscriptionCounts: Equatable, Sendable {
    /// Live chunks transcribed and saved.
    public var transcribed = 0
    /// Live chunks left on disk because the queue was full.
    public var deferred = 0
    /// Saved audio segments transcribed by the catch-up.
    public var caughtUp = 0
    /// Chunks with sound for which the engine returned no text. Their audio
    /// stays pending. Music or noise with no words lands here too, so this
    /// is a warning, not a failure.
    public var emptyWithSound = 0
    /// Chunks or segments that failed. The last reason is in `lastError`.
    public var failed = 0
    /// Finished stretches the offline diarizer labelled again.
    public var relabeledStretches = 0
    /// Transcript rows whose speaker changed in those stretches.
    public var relabeled = 0
    public var lastError: String?

    public init() {}

    /// Both streams' counts together. The last error is `other`'s if it has one.
    func adding(_ other: TranscriptionCounts) -> TranscriptionCounts {
        var sum = self
        sum.transcribed += other.transcribed
        sum.deferred += other.deferred
        sum.caughtUp += other.caughtUp
        sum.emptyWithSound += other.emptyWithSound
        sum.failed += other.failed
        sum.relabeledStretches += other.relabeledStretches
        sum.relabeled += other.relabeled
        sum.lastError = other.lastError ?? lastError
        return sum
    }
}
