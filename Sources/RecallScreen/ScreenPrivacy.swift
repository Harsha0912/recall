import AppKit
import ApplicationServices
import RecallCore

/// The one privacy rule for what is in front: the screen text path and the
/// visual record both ask it, so they can never disagree about a window.
public enum ScreenPrivacy {
    /// Why the front window must not be recorded, or nil when it may be.
    ///
    /// It is `ExclusionList.exclusionReason` plus one more rule: a browser
    /// page whose address we could not read is blocked too, because we
    /// cannot tell whether it is a blocked site.
    public static func reason(
        bundleID: String,
        windowTitle: String,
        url: String?,
        exclusions: ExclusionList
    ) -> ExclusionReason? {
        if let reason = exclusions.exclusionReason(
            bundleID: bundleID,
            windowTitle: windowTitle,
            url: url
        ) {
            return reason
        }
        if BrowserURLReader.isBrowser(bundleID: bundleID) && url == nil {
            return .browserURLUnavailable
        }
        return nil
    }
}

/// Tells the visual record whether the window in front is private right now.
///
/// The capture filter already removes excluded apps and private windows it
/// can recognise by title. This check covers what the filter cannot see: a
/// blocked website, and a private window opened since the filter was last
/// updated. Tests pass a fake.
public protocol FrontWindowCheck: Sendable {
    /// Why frames must be dropped right now, or nil when they may be kept.
    func blockingReason() -> ExclusionReason?
}

/// Never blocks. For the synthetic spike, which has no real windows.
public struct NoFrontWindowCheck: FrontWindowCheck {
    public init() {}
    public func blockingReason() -> ExclusionReason? { nil }
}

/// Reads the front app, its focused window's title and, for a browser, the
/// page address, through Accessibility, and asks `ScreenPrivacy`.
///
/// It reads no page text, so one check costs a few milliseconds, or up to
/// the URL reader's 200 ms limit on a huge page. It runs only for frames
/// that would be kept, at most once or twice a second.
public struct AccessibilityFrontWindowCheck: FrontWindowCheck {
    public var exclusions: ExclusionList
    public var urlReader: BrowserURLReader

    public init(exclusions: ExclusionList, urlReader: BrowserURLReader = BrowserURLReader()) {
        self.exclusions = exclusions
        self.urlReader = urlReader
    }

    public func blockingReason() -> ExclusionReason? {
        guard let app = NSWorkspace.shared.frontmostApplication,
            let bundleID = app.bundleIdentifier
        else {
            return nil
        }
        // A blocked app needs no window read at all.
        if let reason = exclusions.exclusionReason(
            bundleID: bundleID,
            windowTitle: "",
            url: nil
        ) {
            return reason
        }
        // Without Accessibility we cannot read titles or addresses. Only
        // browsers have private windows and sites, so the rule below then
        // blocks every browser and lets other apps through.
        var title = ""
        var url: String?
        if AccessibilityReader.isTrusted {
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appElement, AccessibilityReader.messagingTimeout)
            if let window = AXElementNode(element: appElement).node(kAXFocusedWindowAttribute) {
                title = window.title ?? ""
                if BrowserURLReader.isBrowser(bundleID: bundleID) {
                    url = urlReader.url(in: window)
                }
            }
        }
        return ScreenPrivacy.reason(
            bundleID: bundleID,
            windowTitle: title,
            url: url,
            exclusions: exclusions
        )
    }
}
