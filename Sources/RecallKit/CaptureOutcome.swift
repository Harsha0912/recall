import RecallCore

public enum CaptureOutcome: Equatable, Sendable {
    case saved(Moment)
    case updated(Moment)
    case excluded(ExclusionReason)
    case unchanged
    case nothingOnScreen
}
