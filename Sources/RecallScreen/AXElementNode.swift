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

    var children: [AXElementNode] {
        guard let elements = attribute(kAXChildrenAttribute) as? [AXUIElement] else {
            return []
        }
        return elements.map { AXElementNode(element: $0) }
    }

    var frame: CGRect? {
        guard let position = axValue(kAXPositionAttribute, type: .cgPoint, as: CGPoint.zero),
            let size = axValue(kAXSizeAttribute, type: .cgSize, as: CGSize.zero)
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    private func axValue<Value>(_ name: String, type: AXValueType, as empty: Value) -> Value? {
        guard let value = attribute(name), CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var result = empty
        // swift-format-ignore: NeverForceUnwrap
        let found = AXValueGetValue(value as! AXValue, type, &result)
        return found ? result : nil
    }

    func node(_ name: String) -> AXElementNode? {
        guard let value = attribute(name), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        // swift-format-ignore: NeverForceUnwrap
        return AXElementNode(element: value as! AXUIElement)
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
