import ApplicationServices

public enum OpenPage: Equatable, Sendable {
    case found(String)
    case none
    case unclear
}

public enum BrowserPages {
    public static func find(
        in processID: Int32,
        known: String?,
        button: String,
        needsButton: Bool,
        within budget: Duration = .seconds(1),
        mayRead: (String?) -> Bool,
        name: (String) -> String?
    ) -> OpenPage {
        guard AccessibilityReader.isTrusted else { return .unclear }
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, AccessibilityReader.messagingTimeout)
        let deadline = ContinuousClock.now + budget
        return find(
            in: AXElementNode(element: app).nodes(kAXWindowsAttribute),
            known: known,
            button: button,
            needsButton: needsButton,
            inTime: { ContinuousClock.now < deadline },
            mayRead: mayRead,
            name: name
        )
    }

    static func find<Node: AccessibilityNode>(
        in windows: [Node],
        known: String?,
        button: String,
        needsButton: Bool,
        inTime: () -> Bool,
        mayRead: (String?) -> Bool,
        name: (String) -> String?
    ) -> OpenPage {
        var reader = BrowserURLReader()
        reader.maxDuration = .milliseconds(100)
        var pages: [(name: String, window: Node)] = []
        for window in windows {
            guard inTime() else { break }
            guard mayRead(window.title), let page = reader.url(in: window).flatMap(name)
            else { continue }
            pages.append((page, window))
        }
        let names = Set(pages.map(\.name))
        guard let first = names.first else { return .none }
        if names.count == 1, first == known || !needsButton { return .found(first) }
        let shown = Set(
            pages.filter { shows(button: button, in: $0.window, inTime: inTime) }.map(\.name)
        )
        guard shown.count == 1, let only = shown.first else { return .unclear }
        return .found(only)
    }

    static func shows<Node: AccessibilityNode>(
        button label: String,
        in window: Node,
        limit: Int = 5000,
        inTime: () -> Bool
    ) -> Bool {
        var waiting = [(node: window, inPage: false)]
        var next = 0
        while next < waiting.count, next < limit, inTime() {
            let (node, inPage) = waiting[next]
            next += 1
            let (role, isSecure, children) = node.readNode()
            if isSecure { continue }
            if inPage, role == AccessibilityRole.button, node.label == label || node.title == label
            {
                return true
            }
            let page = inPage || role == AccessibilityRole.webArea
            waiting += (children ?? []).map { ($0, page) }
        }
        return false
    }
}
