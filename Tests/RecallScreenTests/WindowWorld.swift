import CoreGraphics
import Foundation
import RecallCore

@testable import RecallScreen

struct SeededDice: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return (state >> 33) ^ (state << 31)
    }

    mutating func roll(_ sides: Int) -> Int { Int.random(in: 0..<sides, using: &self) }

    mutating func pick<Element>(_ items: [Element]) -> Element { items[roll(items.count)] }
}

final class WindowWorld: @unchecked Sendable {
    enum Page: CaseIterable, Sendable { case allowed, excluded, unread }

    struct Window: Sendable {
        var owner: Int32
        var title: String
        var page: Page
        var isOnScreen = true
        var frame: CGRect
        var parent: UInt32?
    }

    static let screens: [UInt32: CGRect] = [
        1: CGRect(x: 0, y: 0, width: 1_000, height: 700),
        2: CGRect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    static let browsers: Set<Int32> = [20, 21]
    static let excludedApp: Int32 = 30
    static let ownProcessID: Int32 = 1
    static let exclusions: ExclusionList = {
        var list = ExclusionList.defaults
        list.bundleIDs.insert("test.excluded")
        list.hosts.append("excluded.test")
        return list
    }()

    let browser: String
    private let lock = NSLock()
    private var open: [UInt32: Window] = [:]
    private var pages = 0
    private var instant = ContinuousClock.now

    init(browser: String = "test.browser") { self.browser = browser }

    var time: ContinuousClock.Instant { lock.withLock { instant } }

    func pass(_ duration: Duration) { lock.withLock { instant += duration } }

    var all: [(id: UInt32, window: Window)] {
        lock.withLock { open.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } }
    }

    subscript(id: UInt32) -> Window? {
        get { lock.withLock { open[id] } }
        set {
            lock.withLock {
                open[id] = newValue
                for (child, window) in open where window.parent == id {
                    guard let newValue else {
                        open[child] = nil
                        continue
                    }
                    open[child]?.isOnScreen = newValue.isOnScreen
                }
            }
        }
    }

    func opens(
        _ id: UInt32,
        of owner: Int32,
        page: Page = .allowed,
        title: String? = nil,
        on display: UInt32 = 1,
        width: CGFloat = 400,
        attachedTo parent: UInt32? = nil
    ) {
        let name = title ?? nextTitle()
        self[id] = Window(
            owner: owner,
            title: name,
            page: page,
            frame: CGRect(
                x: (display == 1 ? 100 : 1_100) + CGFloat(id),
                y: 100 + CGFloat(id),
                width: width,
                height: 300
            ),
            parent: parent
        )
    }

    func goes(_ id: UInt32, to page: Page, title: String? = nil) {
        let name = title ?? nextTitle()
        lock.withLock {
            open[id]?.page = page
            open[id]?.title = name
        }
    }

    private func nextTitle() -> String {
        lock.withLock {
            pages += 1
            return "Page \(pages)"
        }
    }

    var onScreen: [OnScreenWindow] {
        all.filter(\.window.isOnScreen).map { id, window in
            OnScreenWindow(
                windowID: id,
                processID: window.owner,
                title: window.title,
                frame: window.frame
            )
        }
    }

    func mustHide(_ window: Window) -> Bool {
        if window.owner == Self.excludedApp { return true }
        if Self.exclusions.isPrivateWindow(title: window.title) { return true }
        guard Self.browsers.contains(window.owner) else {
            return window.parent.flatMap { self[$0] }.map(mustHide) ?? false
        }
        return window.page != .allowed || window.title.isEmpty
    }

    func isPictured(
        _ id: UInt32,
        _ window: Window,
        by filter: FilterContents,
        childWindows: Bool
    ) -> Bool {
        let own = filter.shows(windowID: id, processID: window.owner)
        guard childWindows, let parent = window.parent, let above = self[parent] else {
            return own
        }
        let isAboveShown = isPictured(parent, above, by: filter, childWindows: true)
        return filter.apps.contains(window.owner) ? own && isAboveShown : own || isAboveShown
    }

    struct Survey: Sendable {
        var apps: [ScreenApp]
        var windows: [ScreenWindow]
        var reads: BrowserWindowReads

        var owners: [UInt32: Int32] {
            Dictionary(
                windows.map { ($0.windowID, $0.processID) },
                uniquingKeysWith: { first, _ in first }
            )
        }
    }

    func survey(missing: Set<Int32> = [], running: Set<Int32> = [10, 11, 20, 21, 30]) -> Survey {
        let names: [Int32: String] = [
            10: "test.notes", 11: "test.mail", 20: browser, 21: "test.second",
            30: "test.excluded",
        ]
        let present = running.subtracting(missing).sorted()
        var reads = BrowserWindowReads()
        var windows: [ScreenWindow] = []
        for (id, window) in all where present.contains(window.owner) {
            windows.append(
                ScreenWindow(
                    windowID: id,
                    processID: window.owner,
                    title: window.title,
                    frame: window.frame,
                    isOnScreen: window.isOnScreen
                )
            )
            guard Self.browsers.contains(window.owner), window.isOnScreen, !window.title.isEmpty
            else { continue }
            switch window.page {
            case .allowed: reads.addresses[id] = "https://allowed.test"
            case .excluded: reads.addresses[id] = "https://excluded.test"
            case .unread: reads.unreadable.insert(id)
            }
            if window.page != .unread { reads.accessibilityTitles[id] = [window.title] }
        }
        return Survey(
            apps: present.map {
                ScreenApp(
                    processID: $0,
                    bundleID: names[$0] ?? "test.other",
                    kind: Self.browsers.contains($0) ? .browser : .other
                )
            },
            windows: windows,
            reads: reads
        )
    }
}
