import ApplicationServices
import CoreGraphics
import RecallCore

struct WindowTitle: Equatable, Sendable {
    var frame: CGRect?
    var title: String?
}

struct WindowTitleReads: Equatable, Sendable {
    var titles: [UInt32: [String]] = [:]
    var unread: Set<UInt32> = []
    var strayTitles: [Int32: [String]] = [:]
    var trusted = true

    static let budget: Duration = .milliseconds(250)

    func isPrivate(_ window: ScreenWindow, exclusions: ExclusionList) -> Bool {
        let own = titles[window.windowID] ?? []
        let stray = window.isNormalOnScreen ? strayTitles[window.processID] ?? [] : []
        return (own + stray).contains(where: exclusions.isPrivateWindow)
    }

    static func live(
        windows: [ScreenWindow],
        processIDs: Set<Int32>,
        deadline: ContinuousClock.Instant
    ) -> WindowTitleReads {
        guard AccessibilityReader.isTrusted else { return WindowTitleReads(trusted: false) }
        return reads(
            windows: windows,
            processIDs: processIDs,
            inTime: { ContinuousClock.now < deadline },
            candidates: { AXWindowTitles.all(of: $0, until: deadline) }
        )
    }

    static func reads(
        windows: [ScreenWindow],
        processIDs: Set<Int32>,
        inTime: () -> Bool,
        candidates: (Int32) -> [WindowTitle]?
    ) -> WindowTitleReads {
        var reads = WindowTitleReads()
        var listed: [Int32: [WindowTitle]] = [:]
        var failed: Set<Int32> = []
        var paired: [Int32: Set<Int>] = [:]
        let wanted = windows.filter { processIDs.contains($0.processID) && $0.isNormalOnScreen }
        for window in wanted {
            let app = window.processID
            guard !failed.contains(app), inTime() else {
                reads.unread.insert(window.windowID)
                continue
            }
            if listed[app] == nil {
                guard let found = candidates(app) else {
                    failed.insert(app)
                    reads.unread.insert(window.windowID)
                    continue
                }
                listed[app] = found
            }
            let found = listed[app] ?? []
            let matching = found.indices.filter { index in
                let candidate = found[index]
                let samePlace = candidate.frame.map {
                    BrowserWindowAddresses.isSamePlace($0, window.frame)
                }
                return samePlace == true
                    || BrowserWindowAddresses.titleMatches(
                        accessibility: candidate.title,
                        windowList: window.title
                    )
            }
            paired[app, default: []].formUnion(matching)
            let titles = matching.compactMap { found[$0].title }
            if titles.isEmpty {
                reads.unread.insert(window.windowID)
            } else {
                reads.titles[window.windowID] = titles
            }
        }
        for (app, found) in listed {
            let used = paired[app] ?? []
            let stray = found.indices.filter { !used.contains($0) }.compactMap { found[$0].title }
            if !stray.isEmpty { reads.strayTitles[app] = stray }
        }
        return reads
    }
}

extension ScreenWindow {
    var isNormalOnScreen: Bool {
        isOnScreen && (0...Self.floatingLayer).contains(layer)
            && frame.width >= Self.normalMinimumSide && frame.height >= Self.normalMinimumSide
    }
}

enum AXWindowTitles {
    static func all(of processID: Int32, until deadline: ContinuousClock.Instant) -> [WindowTitle]?
    {
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, AccessibilityReader.messagingTimeout)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        guard result == .success, let elements = value as? [AXUIElement] else { return nil }
        var titles: [WindowTitle] = []
        for element in elements {
            guard ContinuousClock.now < deadline else { return nil }
            AXUIElementSetMessagingTimeout(element, AccessibilityReader.messagingTimeout)
            titles.append(
                WindowTitle(
                    frame: AXBrowserWindow.frame(of: element),
                    title: AXBrowserWindow.title(of: element)
                )
            )
        }
        return titles
    }
}
