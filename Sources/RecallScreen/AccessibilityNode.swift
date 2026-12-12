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
    func isSecureTextField(role: String?) -> Bool
}

extension AccessibilityNode {
    public func isSecureTextField(role: String?) -> Bool {
        role == AccessibilityRole.secureTextField || subrole == AccessibilityRole.secureTextField
    }
}
