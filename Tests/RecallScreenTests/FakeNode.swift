@testable import RecallScreen

/// A hand-built accessibility element for tests.
///
/// It is a class so a test can check afterwards whether the walker read its
/// value, which is how we prove password fields are never read.
final class FakeNode: AccessibilityNode {
    let role: String?
    let subrole: String?
    let title: String?
    let label: String?
    let url: String?
    let document: String?
    let children: [FakeNode]
    /// Makes `urlRead` or `documentRead` fail, as if the app did not answer.
    let urlFails: Bool
    let documentFails: Bool
    private let storedValue: String?
    private(set) var valueWasRead = false

    init(
        role: String?,
        subrole: String? = nil,
        value: String? = nil,
        title: String? = nil,
        label: String? = nil,
        url: String? = nil,
        document: String? = nil,
        children: [FakeNode] = [],
        urlFails: Bool = false,
        documentFails: Bool = false
    ) {
        self.role = role
        self.subrole = subrole
        self.storedValue = value
        self.title = title
        self.label = label
        self.url = url
        self.document = document
        self.children = children
        self.urlFails = urlFails
        self.documentFails = documentFails
    }

    var urlRead: AttributeRead { urlFails ? .failed : AttributeRead(url) }
    var documentRead: AttributeRead { documentFails ? .failed : AttributeRead(document) }

    var value: String? {
        valueWasRead = true
        return storedValue
    }

    static func text(_ value: String) -> FakeNode {
        FakeNode(role: "AXStaticText", value: value)
    }

    static func group(_ children: [FakeNode]) -> FakeNode {
        FakeNode(role: "AXGroup", children: children)
    }
}
