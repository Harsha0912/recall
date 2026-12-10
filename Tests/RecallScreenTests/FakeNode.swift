@testable import RecallScreen

/// A hand-built accessibility element for tests.
///
/// It is a class so a test can check afterwards whether the walker read its
/// value, which is how we prove password fields are never read.
final class FakeNode: AccessibilityNode {
    private let storedRole: String?
    /// Makes `role` answer only once, as if the app stopped answering after.
    let roleAnswersOnce: Bool
    private var roleReads = 0
    let subrole: String?
    let title: String?
    let label: String?
    let url: String?
    let document: String?
    private let storedChildren: [FakeNode]
    /// Makes `childrenRead` fail. Like a real node, `children` is then empty.
    let childrenFail: Bool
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
        documentFails: Bool = false,
        childrenFail: Bool = false,
        roleAnswersOnce: Bool = false
    ) {
        self.storedRole = role
        self.subrole = subrole
        self.storedValue = value
        self.title = title
        self.label = label
        self.url = url
        self.document = document
        self.storedChildren = children
        self.childrenFail = childrenFail
        self.roleAnswersOnce = roleAnswersOnce
        self.urlFails = urlFails
        self.documentFails = documentFails
    }

    var role: String? {
        roleReads += 1
        return roleAnswersOnce && roleReads > 1 ? nil : storedRole
    }

    var children: [FakeNode] { childrenFail ? [] : storedChildren }
    var childrenRead: [FakeNode]? { childrenFail ? nil : storedChildren }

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
