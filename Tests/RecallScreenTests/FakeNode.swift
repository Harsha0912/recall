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
        children: [FakeNode] = []
    ) {
        self.role = role
        self.subrole = subrole
        self.storedValue = value
        self.title = title
        self.label = label
        self.url = url
        self.document = document
        self.children = children
    }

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
