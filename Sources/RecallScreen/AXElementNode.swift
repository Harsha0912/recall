import ApplicationServices

/// An `AccessibilityNode` backed by a real macOS accessibility element.
///
/// Every property asks the other app over IPC, so each read costs time.
/// That is why the walker reads only what it needs.
struct AXElementNode: AccessibilityNode {
    let element: AXUIElement

    var role: String? { string(kAXRoleAttribute) }
    var subrole: String? { string(kAXSubroleAttribute) }
    var value: String? { string(kAXValueAttribute) }
    var title: String? { string(kAXTitleAttribute) }
    var label: String? { string(kAXDescriptionAttribute) }
    var url: String? { string(kAXURLAttribute) }
    var document: String? { string(kAXDocumentAttribute) }

    var children: [AXElementNode] {
        guard let elements = attribute(kAXChildrenAttribute) as? [AXUIElement] else {
            return []
        }
        return elements.map { AXElementNode(element: $0) }
    }

    /// Another element this one points at, such as the app's focused window.
    func node(_ name: String) -> AXElementNode? {
        guard let value = attribute(name), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        // The type ID check above makes this cast safe.
        // swift-format-ignore: NeverForceUnwrap
        return AXElementNode(element: value as! AXUIElement)
    }

    /// Reads a text attribute. Address attributes come back as URLs, so we turn
    /// those into strings too.
    private func string(_ name: String) -> String? {
        switch attribute(name) {
        case let text as String:
            return text
        case let url as URL:
            return url.absoluteString
        default:
            return nil
        }
    }

    private func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return result == .success ? value : nil
    }
}
