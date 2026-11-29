/// The accessibility role names we look for, in one place.
///
/// These match the `kAX...Role` constants in Apple's headers. Plain strings
/// keep the tree walk free of macOS imports, so tests can use them too.
enum AccessibilityRole {
    static let secureTextField = "AXSecureTextField"
    static let staticText = "AXStaticText"
    static let textField = "AXTextField"
    static let textArea = "AXTextArea"
    static let comboBox = "AXComboBox"
    static let heading = "AXHeading"
    static let link = "AXLink"
    static let image = "AXImage"
    static let webArea = "AXWebArea"
}
