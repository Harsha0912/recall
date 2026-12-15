import RecallCore

public enum CaptureOutcome: Equatable, Sendable {
    case saved(Moment)
    case updated(Moment)
    case excluded(ExclusionReason)
    case unchanged
    case held
    case nothingOnScreen
}

extension CaptureOutcome {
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
        case .held:
            return "held until the next update"
        case .nothingOnScreen:
            return "nothing to read"
        }
    }

    private static func describe(_ moment: Moment) -> String {
        "\(moment.appName) | \(moment.windowTitle) (\(moment.text.count) characters)"
    }
}
