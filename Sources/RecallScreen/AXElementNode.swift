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

    func readRole() -> (role: String?, isSecure: Bool) {
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(
            element,
            [kAXRoleAttribute, kAXSubroleAttribute] as CFArray,
            AXCopyMultipleAttributeOptions(),
            &values
        )
        guard result == .success, let items = values as? [AnyObject], items.count == 2 else {
            return Self.judgeRole(readString(kAXRoleAttribute)) { readString(kAXSubroleAttribute) }
        }
        let reads = items.map(Self.attributeRead)
        return Self.judgeRole(reads[0]) { reads[1] }
    }

    func readNode() -> (role: String?, isSecure: Bool, children: [Self]?) {
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(
            element,
            [kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute] as CFArray,
            AXCopyMultipleAttributeOptions(),
            &values
        )
        guard result == .success, let items = values as? [AnyObject], items.count == 3 else {
            let (role, isSecure) = Self.judgeRole(readString(kAXRoleAttribute)) {
                readString(kAXSubroleAttribute)
            }
            return (role, isSecure, isSecure ? nil : childrenRead)
        }
        let reads = items.prefix(2).map(Self.attributeRead)
        let (role, isSecure) = Self.judgeRole(reads[0]) { reads[1] }
        return (role, isSecure, isSecure ? nil : Self.children(from: items[2]))
    }

    static func children(from item: AnyObject) -> [AXElementNode]? {
        if let elements = item as? [AXUIElement] {
            return elements.map(bounded)
        }
        return attributeRead(item) == .failed ? nil : []
    }

    static func judgeRole(
        _ role: AttributeRead,
        subrole: () -> AttributeRead
    ) -> (role: String?, isSecure: Bool) {
        let secure = AttributeRead.value(AccessibilityRole.secureTextField)
        if role == .failed || role == secure {
            return (role.text, true)
        }
        let subrole = subrole()
        return (role.text, subrole == .failed || subrole == secure)
    }

    static func attributeRead(_ item: AnyObject) -> AttributeRead {
        if let text = item as? String {
            return .value(text)
        }
        if let url = item as? URL {
            return .value(url.absoluteString)
        }
        guard CFGetTypeID(item) == AXValueGetTypeID() else { return .missing }
        // swift-format-ignore: NeverForceUnwrap
        let value = item as! AXValue
        var error = AXError.success
        guard AXValueGetType(value) == .axError else { return .missing }
        guard AXValueGetValue(value, .axError, &error) else { return .failed }
        return AttributeRead(error: error)
    }

    var children: [AXElementNode] { nodes(kAXChildrenAttribute) }

    func readInterfaceField() -> (label: String?, value: String?) {
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(
            element,
            [kAXDescriptionAttribute, kAXValueAttribute] as CFArray,
            AXCopyMultipleAttributeOptions(),
            &values
        )
        guard result == .success, let items = values as? [AnyObject], items.count == 2 else {
            return (nil, nil)
        }
        return (Self.attributeRead(items[0]).text, Self.attributeRead(items[1]).text)
    }

    func readWebArea() -> (url: AttributeRead, children: [Self]?) {
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(
            element,
            [kAXURLAttribute, kAXChildrenAttribute] as CFArray,
            AXCopyMultipleAttributeOptions(),
            &values
        )
        guard result == .success, let items = values as? [AnyObject], items.count == 2,
            let elements = items[1] as? [AXUIElement]
        else { return (.failed, nil) }
        return (Self.attributeRead(items[0]), elements.map(Self.bounded))
    }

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
