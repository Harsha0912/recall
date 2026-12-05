@testable import RecallScreen

final class FakeNode: AccessibilityNode {
    let subrole: String?
    let title: String?
    let label: String?
    let url: String?
    let document: String?
    let placeholder: String?
    let children: [FakeNode]
    private let storedRole: String?
    private let storedValue: String?
    private(set) var valueWasRead = false
    private(set) var roleReads = 0

    init(
        role: String?,
        subrole: String? = nil,
        value: String? = nil,
        title: String? = nil,
        label: String? = nil,
        url: String? = nil,
        document: String? = nil,
        placeholder: String? = nil,
        children: [FakeNode] = []
    ) {
        self.storedRole = role
        self.subrole = subrole
        self.storedValue = value
        self.title = title
        self.label = label
        self.url = url
        self.document = document
        self.placeholder = placeholder
        self.children = children
    }

    var role: String? {
        roleReads += 1
        return storedRole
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
