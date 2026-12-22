public enum OwnWindowRecording: String, CaseIterable, Codable, Sendable {
    case off
    case whileMarking
    case always

    public func records(marking: Bool) -> Bool {
        switch self {
        case .off: false
        case .whileMarking: marking
        case .always: true
        }
    }
}
