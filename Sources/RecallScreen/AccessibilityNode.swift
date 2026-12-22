public protocol AccessibilityNode {
    var role: String? { get }
    var subrole: String? { get }
    var value: String? { get }
    var title: String? { get }
    var label: String? { get }
    var url: String? { get }
    var document: String? { get }
    var placeholder: String? { get }
    var valueRead: AttributeRead { get }
    var titleRead: AttributeRead { get }
    var labelRead: AttributeRead { get }
    var urlRead: AttributeRead { get }
    var documentRead: AttributeRead { get }
    var childrenRead: [Self]? { get }
    func readInterfaceField() -> (label: String?, value: String?)
    func readWebArea() -> (url: AttributeRead, children: [Self]?)
    func readNode() -> (role: String?, isSecure: Bool, children: [Self]?)
}

extension AccessibilityNode {
    public var valueRead: AttributeRead { AttributeRead(value) }
    public var titleRead: AttributeRead { AttributeRead(title) }
    public var labelRead: AttributeRead { AttributeRead(label) }

    public func readInterfaceField() -> (label: String?, value: String?) {
        (label, value)
    }

    public func readWebArea() -> (url: AttributeRead, children: [Self]?) {
        (urlRead, childrenRead)
    }

    func readRole() -> (role: String?, isSecure: Bool) {
        let role = self.role
        let isSecure =
            role == AccessibilityRole.secureTextField
            || subrole == AccessibilityRole.secureTextField
        return (role, isSecure)
    }

    public func readNode() -> (role: String?, isSecure: Bool, children: [Self]?) {
        let (role, isSecure) = readRole()
        return (role, isSecure, isSecure ? nil : childrenRead)
    }
}
