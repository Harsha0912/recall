import RecallCore

/// What happened to one snapshot after it went through the pipeline.
///
/// The app shows this in its menu and the CLI prints it, so a skipped
/// snapshot always has a visible reason instead of a silent gap.
public enum CaptureOutcome: Equatable, Sendable {
    /// The moment was redacted and saved. Holds the saved, redacted moment.
    case saved(Moment)
    /// The window grew a little, such as a chat reply streaming in, so the
    /// last saved moment was updated in place. Holds the updated moment.
    case updated(Moment)
    /// The exclusion list blocked it. Nothing was stored.
    case excluded(ExclusionReason)
    /// The screen looks the same as the last saved moment.
    case unchanged
    /// No app is in front, the app did not answer in time, or the window had
    /// no title and no text.
    case nothingOnScreen
}
