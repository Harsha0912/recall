import ApplicationServices

struct AXElementNode: AccessibilityNode {
    let element: AXUIElement

    var role: String? { string(kAXRoleAttribute) }
    var subrole: String? { string(kAXSubroleAttribute) }
    var value: String? { string(kAXValueAttribute) }
    var title: String? { string(kAXTitleAttribute) }
    var label: String? { string(kAXDescriptionAttribute) }
    var url: String? { string(kAXURLAttribute) }
    var document: String? { string(kAXDocumentAttribute) }
    var placeholder: String? { string(kAXPlaceholderValueAttribute) }
    var urlRead: AttributeRead { readString(kAXURLAttribute) }
    var documentRead: AttributeRead { readString(kAXDocumentAttribute) }

    func isSecureTextField(role: String?) -> Bool {
        let roleRead = role.map { AttributeRead.value($0) } ?? readString(kAXRoleAttribute)
        if roleRead == .failed || roleRead == .value(AccessibilityRole.secureTextField) {
            return true
        }
        let subrole = readString(kAXSubroleAttribute)
        return subrole == .failed || subrole == .value(AccessibilityRole.secureTextField)
    }

    var children: [AXElementNode] { nodes(kAXChildrenAttribute) }

    var childrenRead: [AXElementNode]? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            element,
            kAXChildrenAttribute as CFString,
            &value
        )
        if let elements = value as? [AXUIElement], result == .success {
            return elements.map(Self.bounded)
        }
        return AttributeRead(error: result) == .failed ? nil : []
    }

    var frame: CGRect? { AXBrowserWindow.frame(of: element) }

    func nodes(_ name: String) -> [AXElementNode] {
        guard let elements = attribute(name) as? [AXUIElement] else { return [] }
        return elements.map(Self.bounded)
    }

    func node(_ name: String) -> AXElementNode? {
        guard let value = attribute(name), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        // swift-format-ignore: NeverForceUnwrap
        return Self.bounded(value as! AXUIElement)
    }

    static func bounded(_ element: AXUIElement) -> AXElementNode {
        AXUIElementSetMessagingTimeout(element, AccessibilityReader.messagingTimeout)
        return AXElementNode(element: element)
    }

    private func string(_ name: String) -> String? {
        readString(name).text
    }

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
