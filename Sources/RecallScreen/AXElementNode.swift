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
    var urlRead: AttributeRead { readString(kAXURLAttribute) }
    var documentRead: AttributeRead { readString(kAXDocumentAttribute) }

    /// Also true when we cannot tell, for example because the app did not
    /// answer in time. Then we skip the node, so a password is never read.
    var isSecureTextField: Bool {
        let role = readString(kAXRoleAttribute)
        if role == .failed || role == .value(AccessibilityRole.secureTextField) {
            return true
        }
        let subrole = readString(kAXSubroleAttribute)
        return subrole == .failed || subrole == .value(AccessibilityRole.secureTextField)
    }

    var children: [AXElementNode] {
        guard let elements = attribute(kAXChildrenAttribute) as? [AXUIElement] else {
            return []
        }
        return elements.map { AXElementNode(element: $0) }
    }

    var childrenRead: [AXElementNode]? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            element,
            kAXChildrenAttribute as CFString,
            &value
        )
        if let elements = value as? [AXUIElement], result == .success {
            return elements.map { AXElementNode(element: $0) }
        }
        return AttributeRead(error: result) == .failed ? nil : []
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
        if case .value(let text) = readString(name) {
            return text
        }
        return nil
    }

    /// Reads a text attribute, and tells an element that has no such text
    /// apart from a question that failed, for example because the app did
    /// not answer in time.
    func readString(_ name: String) -> AttributeRead {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        switch value {
        case let text as String where result == .success:
            return .value(text)
        case let url as URL where result == .success:
            return .value(url.absoluteString)
        default:
            return AttributeRead(error: result)
        }
    }

    private func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return result == .success ? value : nil
    }
}
