import ApplicationServices
import CoreGraphics

/// Reads the page address of every on-screen browser window, front or not,
/// so the capture filter can leave out each window it cannot clear.
///
/// ScreenCaptureKit and Accessibility number windows differently, so a
/// ScreenCaptureKit window is matched to the Accessibility windows of the
/// same app by position and size. A window with no match, or with matches
/// that disagree about the address, gets no address and is left out.
struct BrowserWindowAddresses: Sendable {
    var urlReader = BrowserURLReader()
    /// The longest one refresh may spend reading addresses. Windows not
    /// read in time get no address, so they are left out until next time.
    var budget: Duration = .milliseconds(1_500)

    /// The address of each on-screen window of the apps in `browserPIDs`,
    /// by window ID. Empty without the Accessibility permission.
    func read(windows: [ScreenWindow], browserPIDs: Set<Int32>) -> [UInt32: String] {
        guard AccessibilityReader.isTrusted else { return [:] }
        let deadline = ContinuousClock.now + budget
        var addresses: [UInt32: String] = [:]
        var axWindowsByApp: [Int32: [AXBrowserWindow]] = [:]
        for window in windows where window.isOnScreen && browserPIDs.contains(window.processID) {
            guard ContinuousClock.now < deadline else { break }
            let candidates =
                axWindowsByApp[window.processID]
                ?? AXBrowserWindow.all(of: window.processID, urlReader: urlReader)
            axWindowsByApp[window.processID] = candidates
            addresses[window.windowID] = Self.address(of: window, among: candidates)
        }
        return addresses
    }

    /// The address shown in `window`, read from the Accessibility windows
    /// at the same place. Nil when none is there, or when two windows at
    /// the same place show different addresses.
    static func address(of window: ScreenWindow, among candidates: [some WindowAddressSource])
        -> String?
    {
        let matching = candidates.filter { candidate in
            guard let frame = candidate.frame else { return false }
            return Self.isSamePlace(frame, window.frame)
        }
        let found = Set(matching.map { $0.address() })
        guard found.count == 1, let only = found.first else { return nil }
        return only
    }

    /// Within 2 points on every edge, to allow for rounding.
    static func isSamePlace(_ one: CGRect, _ other: CGRect) -> Bool {
        abs(one.minX - other.minX) <= 2 && abs(one.minY - other.minY) <= 2
            && abs(one.width - other.width) <= 2 && abs(one.height - other.height) <= 2
    }
}

/// A browser window as Accessibility sees it: where it is, and a way to
/// read its page address. Tests use a fake.
protocol WindowAddressSource {
    var frame: CGRect? { get }
    func address() -> String?
}

/// One real Accessibility window of a browser.
struct AXBrowserWindow: WindowAddressSource {
    let node: AXElementNode
    let urlReader: BrowserURLReader
    let frame: CGRect?

    /// The app's windows on the current Space, with their places.
    static func all(of processID: Int32, urlReader: BrowserURLReader) -> [AXBrowserWindow] {
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, AccessibilityReader.messagingTimeout)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        guard result == .success, let elements = value as? [AXUIElement]
        else { return [] }
        return elements.map { element in
            AXBrowserWindow(
                node: AXElementNode(element: element),
                urlReader: urlReader,
                frame: frame(of: element)
            )
        }
    }

    func address() -> String? {
        urlReader.url(in: node)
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
        // The type ID check above makes this cast safe.
        // swift-format-ignore: NeverForceUnwrap
        return (value as! AXValue)
    }
}
