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

extension CaptureOutcome {
    /// One line for `recall capture` to print. It names the app and window
    /// but never the captured text, so a terminal log does not become a
    /// second copy. Window titles come from other apps and can hold escape
    /// codes, so the line goes through `TerminalText.clean`.
    public var logLine: String {
        TerminalText.clean(rawLogLine)
    }

    private var rawLogLine: String {
        switch self {
        case .saved(let moment):
            return "saved: \(Self.describe(moment))"
        case .updated(let moment):
            return "updated: \(Self.describe(moment))"
        case .excluded(let reason):
            return "skipped: \(reason)"
        case .unchanged:
            return "unchanged"
        case .nothingOnScreen:
            return "nothing to read"
        }
    }

    private static func describe(_ moment: Moment) -> String {
        "\(moment.appName) | \(moment.windowTitle) (\(moment.text.count) characters)"
    }
}
