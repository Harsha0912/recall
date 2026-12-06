import AppKit
import ApplicationServices
import RecallCore

public enum ScreenPrivacy {
    public static func reason(
        bundleID: String,
        windowTitle: String,
        url: String?,
        exclusions: ExclusionList,
        isBrowser: Bool? = nil
    ) -> ExclusionReason? {
        if let reason = exclusions.exclusionReason(
            bundleID: bundleID,
            windowTitle: windowTitle,
            url: url
        ) {
            return reason
        }
        if isBrowser ?? BrowserDetection.isListed(bundleID: bundleID), url == nil {
            return .browserURLUnavailable
        }
        return isAlwaysPrivate(bundleID: bundleID) ? .privateWindow : nil
    }

    public static let alwaysPrivateBundleIDs: Set<String> = [
        "org.torproject.torbrowser", "net.mullvad.mullvadbrowser",
    ]

    public static func isAlwaysPrivate(bundleID: String) -> Bool {
        alwaysPrivateBundleIDs.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
    }
}

public protocol FrontWindowCheck: Sendable {
    func blockingReason() -> ExclusionReason?
    func frontAppName() -> String?
}

extension FrontWindowCheck {
    public func frontAppName() -> String? { nil }
}

public struct NoFrontWindowCheck: FrontWindowCheck {
    public init() {}
    public func blockingReason() -> ExclusionReason? { nil }
}

public struct AccessibilityFrontWindowCheck: FrontWindowCheck {
    public var exclusions: ExclusionList
    public var urlReader: BrowserURLReader

    public init(exclusions: ExclusionList, urlReader: BrowserURLReader = BrowserURLReader()) {
        self.exclusions = exclusions
        self.urlReader = urlReader
    }

    public func frontAppName() -> String? {
        NSWorkspace.shared.frontmostApplication?.localizedName
    }

    public func blockingReason() -> ExclusionReason? {
        guard let app = NSWorkspace.shared.frontmostApplication,
            let bundleID = app.bundleIdentifier
        else {
            return nil
        }
        if let reason = exclusions.exclusionReason(
            bundleID: bundleID,
            windowTitle: "",
            url: nil
        ) {
            return reason
        }
        var title = ""
        var url: String?
        let isBrowser = BrowserDetection.shared.isBrowser(
            bundleID: bundleID,
            bundleURL: app.bundleURL
        )
        if AccessibilityReader.isTrusted {
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appElement, AccessibilityReader.messagingTimeout)
            if let window = AXElementNode(element: appElement).node(kAXFocusedWindowAttribute) {
                title = window.title ?? ""
                if isBrowser {
                    url = urlReader.url(in: window)
                }
            }
        }
        return ScreenPrivacy.reason(
            bundleID: bundleID,
            windowTitle: title,
            url: url,
            exclusions: exclusions,
            isBrowser: isBrowser
        )
    }
}
