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
    /// Like `url`, but tells a web area with no address apart from a read
    /// that failed, for example because the browser did not answer in time.
    var urlRead: AttributeRead { get }
    /// Like `document`, but tells a missing document apart from a failed read.
    ///
    /// These two have no default on purpose: a default could not know when a
    /// read failed, and would quietly report it as missing.
    var documentRead: AttributeRead { get }
    /// Like `children`, but nil when the read failed, so a failed read is not
    /// taken for an element with no children. No default, for the same reason.
    var childrenRead: [Self]? { get }
    /// True for password fields. Their value must never be read.
    var isSecureTextField: Bool { get }
}

extension AccessibilityNode {
    public var isSecureTextField: Bool {
        role == AccessibilityRole.secureTextField || subrole == AccessibilityRole.secureTextField
    }

}
