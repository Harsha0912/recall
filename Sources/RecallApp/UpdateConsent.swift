enum UpdateConsent: String, CaseIterable, Sendable {
    case undecided
    case off
    case notify
    case automatic

    static let answerKey = "SUEnableAutomaticChecks"

    init(answer: Bool?, downloads: Bool) {
        switch answer {
        case nil: self = .undecided
        case .some(false): self = .off
        case .some(true): self = downloads ? .automatic : .notify
        }
    }

    var checksAutomatically: Bool { self == .notify || self == .automatic }

    var downloadsAutomatically: Bool { self == .automatic }

    var title: String {
        switch self {
        case .undecided: "Not chosen yet"
        case .off: "Off"
        case .notify: "Ask before installing"
        case .automatic: "Install automatically"
        }
    }
}
