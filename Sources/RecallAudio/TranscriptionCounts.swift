public struct TranscriptionCounts: Equatable, Sendable {
    public var transcribed = 0
    public var deferred = 0
    public var caughtUp = 0
    public var emptyWithSound = 0
    public var failed = 0
    public var relabeledStretches = 0
    public var relabeled = 0
    public var lastError: String?

    public init() {}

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
