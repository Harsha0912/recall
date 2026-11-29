import RecallKit

extension CaptureOutcome {
    /// A short label for the log that never includes captured text.
    var logLabel: String {
        switch self {
        case .saved: "saved"
        case .updated: "updated"
        case .excluded: "excluded"
        case .unchanged: "unchanged"
        case .nothingOnScreen: "nothing on screen"
        }
    }
}
