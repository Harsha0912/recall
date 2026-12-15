import RecallKit

extension CaptureOutcome {
    var logLabel: String {
        switch self {
        case .saved: "saved"
        case .updated: "updated"
        case .excluded: "excluded"
        case .unchanged: "unchanged"
        case .held: "held"
        case .nothingOnScreen: "nothing on screen"
        }
    }
}
