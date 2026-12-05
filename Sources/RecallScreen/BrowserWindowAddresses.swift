import ApplicationServices
import CoreGraphics

struct BrowserWindowAddresses: Sendable {
    var urlReader = BrowserURLReader()
    var budget: Duration = .milliseconds(1_500)

    func read(windows: [ScreenWindow], browserPIDs: Set<Int32>) -> [UInt32: String] {
        reads(windows: windows, browserPIDs: browserPIDs).addresses
    }

    func reads(windows: [ScreenWindow], browserPIDs: Set<Int32>) -> BrowserWindowReads {
        let browserWindows = windows.filter { browserPIDs.contains($0.processID) }
        guard AccessibilityReader.isTrusted else {
            return BrowserWindowReads(
                unreadable: Set(browserWindows.map(\.windowID)),
                trusted: false
            )
        }
        let deadline = ContinuousClock.now + budget
        return Self.reads(
            windows: browserWindows,
            inTime: { ContinuousClock.now < deadline },
            candidates: { AXBrowserWindow.all(of: $0, urlReader: urlReader) }
        )
    }

    static func reads<Source: WindowAddressSource>(
        windows: [ScreenWindow],
        inTime: () -> Bool,
        candidates: (Int32) -> [Source]
    ) -> BrowserWindowReads {
        var reads = BrowserWindowReads()
        var candidatesByApp: [Int32: [Source]] = [:]
        for window in windows {
            guard inTime() else {
                reads.unreadable.insert(window.windowID)
                reads.facts[window.windowID] = WindowReadFacts(outOfTime: true)
                continue
            }
            let found = candidatesByApp[window.processID] ?? candidates(window.processID)
            candidatesByApp[window.processID] = found
            let (read, facts) = examine(window, among: found, alongside: windows)
            reads.facts[window.windowID] = facts
            switch read {
            case .address(let address): reads.addresses[window.windowID] = address
            case .internalPage: reads.internalPages.insert(window.windowID)
            case .sourceView(let address): reads.sourceViews[window.windowID] = address
            case .unreadable: reads.unreadable.insert(window.windowID)
            case nil: break
            }
        }
        return reads
    }

    static func address(of window: ScreenWindow, among candidates: [some WindowAddressSource])
        -> String?
    {
        guard case .address(let address) = reading(of: window, among: candidates) else {
            return nil
        }
        return address
    }

    static func reading(
        of window: ScreenWindow,
        among candidates: [some WindowAddressSource],
        alongside windows: [ScreenWindow] = []
    ) -> WindowRead? {
        examine(window, among: candidates, alongside: windows).read
    }

    static func examine(
        _ window: ScreenWindow,
        among candidates: [some WindowAddressSource],
        alongside windows: [ScreenWindow]
    ) -> (read: WindowRead?, facts: WindowReadFacts) {
        let samePlace = candidates.filter { candidate in
            guard let frame = candidate.frame else { return false }
            return Self.isSamePlace(frame, window.frame)
        }
        let placeTwins = windows.filter {
            $0.windowID != window.windowID && $0.processID == window.processID
                && Self.isSamePlace($0.frame, window.frame)
        }
        let sameTitle = candidates.filter { !window.title.isEmpty && $0.title == window.title }
        var facts = WindowReadFacts(
            listed: !samePlace.isEmpty || !sameTitle.isEmpty,
            minimized: (samePlace + sameTitle).first?.minimized,
            sharesFrame: !placeTwins.isEmpty
        )
        let isAlone = placeTwins.isEmpty && window.isOnScreen && samePlace.count == 1
        let placeWindows = placeTwins + [window]
        if !samePlace.isEmpty, samePlace.count < placeWindows.count,
            !Self.pairsOneToOne(placeWindows, samePlace.map { $0.title ?? "" })
        {
            return (.unreadable, facts)
        }
        let matching = isAlone ? samePlace : samePlace.filter { ($0.title ?? "") == window.title }
        guard !matching.isEmpty else { return (nil, facts) }
        let titleTwins = placeTwins.filter { $0.title == window.title }.count
        guard matching.count > titleTwins else { return (.unreadable, facts) }
        let walks = matching.map { $0.walk() }
        facts.walk = walks.first
        facts.walk?.hitLimit = walks.contains { $0.hitLimit }
        let found = Set(walks.map(\.page))
        guard found.count == 1, let only = found.first else { return (.unreadable, facts) }
        switch only {
        case .address(let address): return (.address(address), facts)
        case .internalPage: return (.internalPage, facts)
        case .sourceView(let address): return (.sourceView(address), facts)
        case .unread: return (.unreadable, facts)
        }
    }

    static func pairsOneToOne(_ windows: [ScreenWindow], _ titles: [String]) -> Bool {
        let paired = titles.allSatisfy { title in
            titles.count { $0 == title } == 1 && windows.count { $0.title == title } == 1
        }
        return paired && windows.allSatisfy { !$0.isOnScreen || titles.contains($0.title) }
    }

    static func isSamePlace(_ one: CGRect, _ other: CGRect) -> Bool {
        abs(one.minX - other.minX) <= 2 && abs(one.minY - other.minY) <= 2
            && abs(one.width - other.width) <= 2 && abs(one.height - other.height) <= 2
    }
}

enum WindowRead: Equatable, Sendable {
    case address(String)
    case internalPage
    case sourceView(String)
    case unreadable
}

struct BrowserWindowReads: Equatable, Sendable {
    var addresses: [UInt32: String] = [:]
    var unreadable: Set<UInt32> = []
    var trusted = true
    var internalPages: Set<UInt32> = []
    var sourceViews: [UInt32: String] = [:]
    var facts: [UInt32: WindowReadFacts] = [:]
}

struct WindowReadFacts: Equatable, Sendable {
    var listed = false
    var minimized: Bool?
    var walk: PageWalk?
    var sharesFrame = false
    var outOfTime = false
}

protocol WindowAddressSource {
    var frame: CGRect? { get }
    var title: String? { get }
    var minimized: Bool? { get }
    func address() -> String?
    func page() -> BrowserPage
    func walk() -> PageWalk
}

extension WindowAddressSource {
    var title: String? { nil }

    var minimized: Bool? { nil }

    func page() -> BrowserPage {
        address().map(BrowserPage.address) ?? .unread
    }

    func walk() -> PageWalk {
        PageWalk(page: page())
    }
}

struct AXBrowserWindow: WindowAddressSource {
    let node: AXElementNode
    let urlReader: BrowserURLReader
    let frame: CGRect?
    let title: String?
    let minimized: Bool?

    static func all(of processID: Int32, urlReader: BrowserURLReader) -> [AXBrowserWindow] {
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, AccessibilityReader.messagingTimeout)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        guard result == .success, let elements = value as? [AXUIElement]
        else { return [] }
        return elements.map { element in
            AXBrowserWindow(
                node: AXElementNode(element: element),
                urlReader: urlReader,
                frame: frame(of: element),
                title: title(of: element),
                minimized: minimized(element)
            )
        }
    }

    func address() -> String? {
        urlReader.url(in: node)
    }

    func page() -> BrowserPage {
        urlReader.page(in: node)
    }

    func walk() -> PageWalk {
        urlReader.walk(in: node)
    }

    private static func minimized(_ element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &value)
                == .success
        else { return nil }
        return value as? Bool
    }

    private static func title(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value)
                == .success
        else { return nil }
        return value as? String
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = axValue(element, kAXPositionAttribute),
            AXValueGetValue(position, .cgPoint, &origin),
            let extent = axValue(element, kAXSizeAttribute),
            AXValueGetValue(extent, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func axValue(_ element: AXUIElement, _ name: String) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        // swift-format-ignore: NeverForceUnwrap
        return (value as! AXValue)
    }
}
