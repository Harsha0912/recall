import ApplicationServices

/// What happened when we asked another app for one text attribute.
enum AttributeRead: Equatable {
    /// The text the app gave back.
    case value(String)
    /// The element has no such attribute, or it has no value.
    case missing
    /// The question failed, for example because the app did not answer
    /// before the messaging timeout.
    case failed

    /// The result for a read that did not give back text.
    init(error: AXError) {
        switch error {
        case .noValue, .attributeUnsupported, .success:
            // A success with something that is not text counts as no text.
            self = .missing
        default:
            self = .failed
        }
    }
}
