import ApplicationServices

public enum BrowserPages {
    public static func isOpen(
        in processID: Int32,
        button: String? = nil,
        within budget: Duration = .seconds(1),
        where matches: (String) -> Bool
    ) -> Bool {
        guard AccessibilityReader.isTrusted else { return false }
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, AccessibilityReader.messagingTimeout)
        let deadline = ContinuousClock.now + budget
        return isOpen(
            in: AXElementNode(element: app).nodes(kAXWindowsAttribute),
            button: button,
            inTime: { ContinuousClock.now < deadline },
            where: matches
        )
    }

    static func isOpen<Node: AccessibilityNode>(
        in windows: [Node],
        button: String?,
        inTime: () -> Bool,
        where matches: (String) -> Bool
    ) -> Bool {
        var reader = BrowserURLReader()
        reader.maxDuration = .milliseconds(100)
        for window in windows {
            guard inTime() else { return false }
            guard let address = reader.url(in: window), matches(address) else { continue }
            guard let button else { return true }
            if shows(button: button, in: window, inTime: inTime) { return true }
        }
        return false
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
