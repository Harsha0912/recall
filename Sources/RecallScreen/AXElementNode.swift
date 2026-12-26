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
    var isInGecko: Bool {
        var processID: pid_t = 0
        guard AXUIElementGetPid(element, &processID) == .success else { return true }
        return GeckoBrowser.owns(processID: processID)
    }
    var valueRead: AttributeRead { readString(kAXValueAttribute) }
    var titleRead: AttributeRead { readString(kAXTitleAttribute) }
    var labelRead: AttributeRead { readString(kAXDescriptionAttribute) }
    var urlRead: AttributeRead { readString(kAXURLAttribute) }
    var documentRead: AttributeRead { readString(kAXDocumentAttribute) }

    func readNode() -> (role: String?, isSecure: Bool, children: [Self]?) {
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute]
        guard let items = copyValues(names) else {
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
        guard subrole != .failed else { return (nil, true) }
        return (role.text, subrole == secure)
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

    func readInterfaceField() -> (label: String?, value: String?) {
        guard let items = copyValues([kAXDescriptionAttribute, kAXValueAttribute]) else {
            return (nil, nil)
        }
        return (Self.attributeRead(items[0]).text, Self.attributeRead(items[1]).text)
    }

    func readWebArea() -> (url: AttributeRead, children: [Self]?) {
        guard let items = copyValues([kAXURLAttribute, kAXChildrenAttribute]),
            let elements = items[1] as? [AXUIElement]
        else { return (.failed, nil) }
        return (Self.attributeRead(items[0]), elements.map(Self.bounded))
    }

    var childrenRead: [AXElementNode]? {
        var value: CFTypeRef?
        var error = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        if error == .success, let value {
            return Self.children(from: value)
        }
        return AXValueCreate(.axError, &error).flatMap { Self.children(from: $0) }
    }

    func shownCharacters() -> NSRange? {
        guard let value = attribute(kAXVisibleCharacterRangeAttribute),
            CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        let boxed = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetValue(boxed, .cfRange, &range), range.location >= 0, range.length > 0
        else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func shownChildren() -> ((AXElementNode) -> ShownPart)? {
        for name in [kAXVisibleRowsAttribute, kAXVisibleChildrenAttribute] {
            let shown = Set(nodes(name).map(\.element))
            if !shown.isEmpty { return { shown.contains($0.element) ? .whole : .hidden } }
        }
        return nil
    }

    func shownPage() -> ((AXElementNode) -> ShownPart)? {
        let deadline = ContinuousClock.now + Self.longestPageQuestion
        var results: [AXElementNode] = []
        for key in ["AXStaticTextSearchKey", "AXTextFieldSearchKey", "AXGraphicSearchKey"] {
            guard ContinuousClock.now < deadline else { return nil }
            let found = shownInPage(key)
            if found == nil, key != "AXGraphicSearchKey" { return nil }
            results += found ?? []
        }
        var shown: Set<AXUIElement> = []
        var above: Set<AXUIElement> = [element]
        for found in results {
            guard ContinuousClock.now < deadline else { return nil }
            var path: [AXUIElement] = []
            var next = found.node(kAXParentAttribute)?.element
            while let parent = next, !above.contains(parent), path.count < Self.deepestPage {
                guard ContinuousClock.now < deadline else { return nil }
                path.append(parent)
                next = Self.bounded(parent).node(kAXParentAttribute)?.element
            }
            guard let next, above.contains(next) else { continue }
            above.formUnion(path)
            shown.insert(found.element)
        }
        guard !shown.isEmpty else { return nil }
        return { node in
            if above.contains(node.element) { return .partly }
            return shown.contains(node.element) ? .whole : .hidden
        }
    }

    private static let longestPageQuestion: Duration = .milliseconds(250)
    private static let deepestPage = 60
    private static let mostResults = 1_000

    private func shownInPage(_ key: String) -> [AXElementNode]? {
        let asked: [String: Any] = [
            "AXDirection": "AXDirectionNext", "AXImmediateDescendantsOnly": false,
            "AXResultsLimit": Self.mostResults, "AXSearchKey": key, "AXVisibleOnly": true,
        ]
        var value: CFTypeRef?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXUIElementsForSearchPredicate" as CFString,
            asked as CFDictionary,
            &value
        )
        guard result == .success, let found = value as? [AXUIElement],
            found.count < Self.mostResults
        else { return nil }
        return found.map(Self.bounded)
    }

    private func copyValues(_ names: [String]) -> [AnyObject]? {
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(
            element,
            names as CFArray,
            AXCopyMultipleAttributeOptions(),
            &values
        )
        let items = values as? [AnyObject]
        return result == .success && items?.count == names.count ? items : nil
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
