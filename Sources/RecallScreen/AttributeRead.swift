import ApplicationServices

public enum AttributeRead: Equatable, Sendable {
    case value(String)
    case missing
    case failed

    init(_ text: String?) {
        self = text.map { .value($0) } ?? .missing
    }

    init(error: AXError) {
        switch error {
        case .noValue, .attributeUnsupported, .success:
            self = .missing
        default:
            self = .failed
        }
    }

    var text: String? {
        guard case .value(let text) = self else {
            return nil
        }
        return text
    }
}
