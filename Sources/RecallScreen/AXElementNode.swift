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

    var children: [AXElementNode] { nodes(kAXChildrenAttribute) }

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
