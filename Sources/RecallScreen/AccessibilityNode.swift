public protocol AccessibilityNode {
    var role: String? { get }
    var subrole: String? { get }
    var value: String? { get }
    var title: String? { get }
    var label: String? { get }
    var url: String? { get }
    var document: String? { get }
    var placeholder: String? { get }
    var children: [Self] { get }
    var urlRead: AttributeRead { get }
    var documentRead: AttributeRead { get }
    var childrenRead: [Self]? { get }
    func readRole() -> (role: String?, isSecure: Bool)
}

extension AccessibilityNode {
    public func readRole() -> (role: String?, isSecure: Bool) {
        let role = self.role
        let isSecure =
            role == AccessibilityRole.secureTextField
            || subrole == AccessibilityRole.secureTextField
        return (role, isSecure)
    }
}
