/// One element in an app's accessibility tree, such as a window, a button or
/// a piece of text.
///
/// The real type wraps macOS `AXUIElement`. Tests use a fake tree built from
/// plain structs, so the tree walk can be tested in CI, where no app has
/// accessibility permission.
///
/// Each property is read only when asked for. That matters for secure text
/// fields: the walker checks `role` and `subrole` first and never asks a
/// password field for its `value`.
public protocol AccessibilityNode {
    /// For example `AXStaticText`, `AXTextField` or `AXWebArea`.
    var role: String? { get }
    /// A finer kind inside the role, for example `AXSecureTextField`.
    var subrole: String? { get }
    /// The text inside a text element.
    var value: String? { get }
    /// The visible label, such as a window title or a link's text.
    var title: String? { get }
    /// A label for screen readers, such as an image's alt text.
    var label: String? { get }
    /// The page address of a web area (`AXURL`).
    var url: String? { get }
    /// The document a window shows, often a file or page address (`AXDocument`).
    var document: String? { get }
    var children: [Self] { get }
}

extension AccessibilityNode {
    /// True for password fields. Their value must never be read.
    var isSecureTextField: Bool {
        role == AccessibilityRole.secureTextField || subrole == AccessibilityRole.secureTextField
    }

    /// Finds the first node, in breadth-first order, that passes `test`.
    /// Stops after `maxNodes` so a huge tree cannot stall the caller.
    func firstNode(maxNodes: Int, where test: (Self) -> Bool) -> Self? {
        var queue = [self]
        var visited = 0
        while !queue.isEmpty && visited < maxNodes {
            let node = queue.removeFirst()
            visited += 1
            if test(node) {
                return node
            }
            if !node.isSecureTextField {
                queue.append(contentsOf: node.children)
            }
        }
        return nil
    }
}
