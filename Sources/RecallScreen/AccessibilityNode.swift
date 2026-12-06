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
}

extension AccessibilityNode {
    func isSecureTextField(role: String?) -> Bool {
        role == AccessibilityRole.secureTextField || subrole == AccessibilityRole.secureTextField
    }
}
