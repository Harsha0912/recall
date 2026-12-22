@testable import RecallScreen

final class FakeNode: AccessibilityNode {
    let subrole: String?
    let title: String?
    let label: String?
    let url: String?
    let document: String?
    let placeholder: String?
    private let storedChildren: [FakeNode]
    private let storedRole: String?
    private let storedValue: String?
    let roleAnswersOnce: Bool
    let childrenFail: Bool
    let urlFails: Bool
    let documentFails: Bool
    let textFails: Bool
    private(set) var valueWasRead = false
    private(set) var roleReads = 0
    private(set) var nodeReads = 0
    private(set) var childrenReads = 0

    init(
        role: String?,
        subrole: String? = nil,
        value: String? = nil,
        title: String? = nil,
        label: String? = nil,
        url: String? = nil,
        document: String? = nil,
        placeholder: String? = nil,
        children: [FakeNode] = [],
        urlFails: Bool = false,
        documentFails: Bool = false,
        childrenFail: Bool = false,
        textFails: Bool = false,
        roleAnswersOnce: Bool = false
    ) {
        self.storedRole = role
        self.subrole = subrole
        self.storedValue = value
        self.title = title
        self.label = label
        self.url = url
        self.document = document
        self.placeholder = placeholder
        self.storedChildren = children
        self.urlFails = urlFails
        self.documentFails = documentFails
        self.childrenFail = childrenFail
        self.textFails = textFails
        self.roleAnswersOnce = roleAnswersOnce
    }

    var role: String? {
        roleReads += 1
        return roleAnswersOnce && roleReads > 1 ? nil : storedRole
    }

    var value: String? {
        valueWasRead = true
        return storedValue
    }

    private var listedChildren: [FakeNode]? { childrenFail ? nil : storedChildren }

    var childrenRead: [FakeNode]? {
        childrenReads += 1
        return listedChildren
    }

    func readNode() -> (role: String?, isSecure: Bool, children: [FakeNode]?) {
        nodeReads += 1
        let (role, isSecure) = readRole()
        return (role, isSecure, listedChildren)
    }

    var valueRead: AttributeRead { textFails ? .failed : AttributeRead(value) }
    var titleRead: AttributeRead { textFails ? .failed : AttributeRead(title) }
    var labelRead: AttributeRead { textFails ? .failed : AttributeRead(label) }
    var urlRead: AttributeRead { urlFails ? .failed : AttributeRead(url) }
    var documentRead: AttributeRead { documentFails ? .failed : AttributeRead(document) }

    static func text(_ value: String) -> FakeNode {
        FakeNode(role: "AXStaticText", value: value)
    }

    static func group(_ children: [FakeNode]) -> FakeNode {
        FakeNode(role: "AXGroup", children: children)
    }
}
