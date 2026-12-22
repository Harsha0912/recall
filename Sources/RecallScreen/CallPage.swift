import ApplicationServices
import os

public enum CallPageState: Equatable, Sendable {
    case open, gone, unreadable
}

struct CallPage<Node: AccessibilityNode> {
    struct Rules {
        let button: String
        let needsButton: Bool
        let room: (String) -> String?
        var commonTitles: Set<String> = []
        var maxNodes = 5000
        var mayRead: (String?) -> Bool = { _ in true }
    }

    let room: String
    private let window: Node
    private var title: String?
    private var button: Node?
    private var misses = 0
    private var looks = 0

    static func find(in windows: [Node], rules: Rules, inTime: () -> Bool) -> Self? {
        var pages: [(room: String, window: Node)] = []
        for window in windows {
            guard inTime() else { break }
            guard rules.mayRead(window.title),
                let room = Self.page(in: window).address.flatMap(rules.room)
            else { continue }
            pages.append((room, window))
        }
        let isAlone = Set(pages.map(\.room)).count == 1
        let found = pages.compactMap { room, window -> Self? in
            let (page, button) = search(window, rules: rules, inTime: inTime)
            guard button != nil || (isAlone && !rules.needsButton) else { return nil }
            return Self(
                room: room,
                window: window,
                title: Self.title(of: page, rules: rules),
                button: button
            )
        }
        guard Set(found.map(\.room)).count == 1 else { return nil }
        return found.first { $0.button != nil } ?? found.first
    }

    mutating func look(in listed: [Node], rules: Rules, inTime: () -> Bool) -> CallPageState {
        var home: Node?
        var others: [Node] = []
        var isInBackground = false
        var unreadable = false
        var ranOut = false
        for (index, window) in ([window] + listed).enumerated() {
            guard inTime() else {
                ranOut = true
                break
            }
            guard window.role != nil else {
                unreadable = unreadable || index > 0 || listed.isEmpty
                continue
            }
            let name = window.title
            guard rules.mayRead(name) else {
                unreadable = unreadable || name?.isEmpty != false
                continue
            }
            let shown = Self.page(in: window)
            if let room = shown.address.flatMap(rules.room) {
                if room != self.room {
                    others.append(window)
                } else if home == nil {
                    home = window
                }
                continue
            }
            let own = shown != .unread && names(name) ? 1 : 0
            if !isInBackground, tabs(in: window, limit: rules.maxNodes, inTime: inTime) > own {
                isInBackground = true
            }
            unreadable = unreadable || shown == .unread
        }
        if let home {
            if !others.isEmpty {
                let isHere = Self.search(home, rules: rules, inTime: inTime).button != nil
                let isElsewhere = others.contains {
                    Self.search($0, rules: rules, inTime: inTime).button != nil
                }
                guard inTime() else { return .unreadable }
                guard isHere, !isElsewhere else { return .gone }
            }
            return front(home, rules: rules, inTime: inTime)
        }
        guard others.isEmpty else { return .gone }
        if isInBackground, !ranOut {
            misses = 0
            return .open
        }
        return unreadable || ranOut || !inTime() ? .unreadable : .gone
    }

    private mutating func front(_ window: Node, rules: Rules, inTime: () -> Bool)
        -> CallPageState
    {
        if looks % 5 == 0 {
            let page = Self.search(window, rules: rules, inTime: inTime, inside: false).page
            title = Self.title(of: page, rules: rules) ?? title
        }
        let searches = looks < 30 ? looks % 5 == 0 : looks % 30 == 0
        looks += 1
        guard let known = button else {
            if searches { button = Self.search(window, rules: rules, inTime: inTime).button }
            return .open
        }
        if known.role == AccessibilityRole.button, Self.named(known, rules.button) {
            misses = 0
            return .open
        }
        if let found = Self.search(window, rules: rules, inTime: inTime).button {
            button = found
            misses = 0
            return .open
        }
        guard inTime() else { return .unreadable }
        misses += 1
        return misses > 1 ? .gone : .unreadable
    }

    private func names(_ label: String?) -> Bool {
        guard let label else { return false }
        if label.lowercased().contains(room) { return true }
        guard let title else { return false }
        return label == title || label.hasPrefix(title + " - ")
    }

    private func tabs(in window: Node, limit: Int, inTime: () -> Bool) -> Int {
        var found = 0
        var waiting = [window]
        var next = 0
        while next < waiting.count, next < limit, inTime() {
            let node = waiting[next]
            next += 1
            let (role, isSecure, children) = node.readNode()
            if isSecure || role == AccessibilityRole.webArea { continue }
            if role == AccessibilityRole.radioButton || node.subrole == AccessibilityRole.tabButton
            {
                if names(node.title) || names(node.label) { found += 1 }
                continue
            }
            waiting += children ?? []
        }
        return found
    }

    private static func page(in window: Node) -> BrowserPage {
        var reader = BrowserURLReader()
        reader.maxDuration = .milliseconds(100)
        return reader.page(in: window)
    }

    private static func named(_ node: Node, _ label: String) -> Bool {
        node.label == label || node.title == label
    }

    private static func title(of page: Node?, rules: Rules) -> String? {
        guard let title = page?.title, !title.isEmpty,
            !rules.commonTitles.contains(title.lowercased())
        else { return nil }
        return title
    }

    private static func search(
        _ window: Node,
        rules: Rules,
        inTime: () -> Bool,
        inside: Bool = true
    ) -> (page: Node?, button: Node?) {
        var page: Node?
        var waiting = [(node: window, inPage: false)]
        var next = 0
        while next < waiting.count, next < rules.maxNodes, inTime() {
            let (node, inPage) = waiting[next]
            next += 1
            let (role, isSecure, children) = node.readNode()
            if isSecure { continue }
            if inPage, role == AccessibilityRole.button, named(node, rules.button) {
                return (page, node)
            }
            let isPage = role == AccessibilityRole.webArea
            if isPage, page == nil { page = node }
            if isPage, !inside { return (page, nil) }
            waiting += (children ?? []).map { ($0, inPage || isPage) }
        }
        return (page, nil)
    }
}

public final class BrowserCallPage: @unchecked Sendable {
    private let processID: Int32
    private let rules: CallPage<AXElementNode>.Rules
    private let budget: Duration
    private let page: OSAllocatedUnfairLock<CallPage<AXElementNode>>

    public let room: String

    private init(
        processID: Int32,
        rules: CallPage<AXElementNode>.Rules,
        budget: Duration,
        page: CallPage<AXElementNode>
    ) {
        self.processID = processID
        self.rules = rules
        self.budget = budget
        self.page = OSAllocatedUnfairLock(uncheckedState: page)
        room = page.room
    }

    public static func find(
        in processID: Int32,
        button: String,
        needsButton: Bool,
        commonTitles: Set<String>,
        within budget: Duration = .seconds(1),
        mayRead: @escaping @Sendable (String?) -> Bool,
        room: @escaping @Sendable (String) -> String?
    ) -> BrowserCallPage? {
        guard AccessibilityReader.isTrusted else { return nil }
        let rules = CallPage<AXElementNode>.Rules(
            button: button,
            needsButton: needsButton,
            room: room,
            commonTitles: commonTitles,
            mayRead: mayRead
        )
        let deadline = ContinuousClock.now + budget
        guard
            let page = CallPage.find(
                in: windows(of: processID),
                rules: rules,
                inTime: { ContinuousClock.now < deadline }
            )
        else { return nil }
        return BrowserCallPage(processID: processID, rules: rules, budget: budget, page: page)
    }

    public func look() -> CallPageState {
        guard AccessibilityReader.isTrusted else { return .unreadable }
        let deadline = ContinuousClock.now + budget
        let listed = Self.windows(of: processID)
        return page.withLockUnchecked {
            $0.look(in: listed, rules: rules, inTime: { ContinuousClock.now < deadline })
        }
    }

    private static func windows(of processID: Int32) -> [AXElementNode] {
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, AccessibilityReader.messagingTimeout)
        return AXElementNode(element: app).nodes(kAXWindowsAttribute)
    }
}
