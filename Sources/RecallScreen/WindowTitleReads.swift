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

    static func recorded(
        windows: [ScreenWindow],
        processIDs: Set<Int32>,
        records: WindowRecords,
        deadline: ContinuousClock.Instant
    ) -> WindowTitleReads {
        guard AccessibilityReader.isTrusted else { return WindowTitleReads(trusted: false) }
        return records.titleReads(
            windows: windows,
            processIDs: processIDs,
            inTime: { ContinuousClock.now < deadline },
            candidates: { AXWindowTitles.all(of: $0, until: deadline) }
        )
    }

    static func pair(_ windows: [ScreenWindow], with found: [WindowTitle]) -> (
        titles: [UInt32: [String]], stray: [String]
    ) {
        var titles: [UInt32: [String]] = [:]
        var used = Set<Int>()
        for window in windows {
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
            used.formUnion(matching)
            let named = matching.compactMap { found[$0].title }
            if !named.isEmpty { titles[window.windowID] = named }
        }
        let stray = found.indices.filter { !used.contains($0) }.compactMap { found[$0].title }
        return (titles, stray)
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
