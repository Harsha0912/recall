import AppKit
import ApplicationServices
import RecallCore

public enum ScreenPrivacy {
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

public struct FrontWindowReading: Equatable, Sendable {
    public var blockedBy: ExclusionReason?
    public var appName: String?
    public var processID: Int32?
    public var windowTitle: String?

    public init(
        blockedBy: ExclusionReason? = nil,
        appName: String? = nil,
        processID: Int32? = nil,
        windowTitle: String? = nil
    ) {
        self.blockedBy = blockedBy
        self.appName = appName
        self.processID = processID
        self.windowTitle = windowTitle
    }
}

public protocol FrontWindowCheck: Sendable {
    func blockingReason() -> ExclusionReason?
    func frontAppName() -> String?
    func reading() -> FrontWindowReading
}

extension FrontWindowCheck {
    public func frontAppName() -> String? { nil }

    public func reading() -> FrontWindowReading {
        let reason = blockingReason()
        return FrontWindowReading(blockedBy: reason, appName: reason == nil ? nil : frontAppName())
    }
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
        reading().blockedBy
    }

    public func reading() -> FrontWindowReading {
        guard let app = NSWorkspace.shared.frontmostApplication,
            let bundleID = app.bundleIdentifier
        else {
            return FrontWindowReading()
        }
        var result = FrontWindowReading(appName: app.localizedName)
        if let reason = exclusions.exclusionReason(
            bundleID: bundleID,
            windowTitle: "",
            url: nil
        ) {
            result.blockedBy = reason
            return result
        }
        var title = ""
        var url: String?
        if AccessibilityReader.isTrusted {
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appElement, AccessibilityReader.messagingTimeout)
            if let window = AXElementNode(element: appElement).node(kAXFocusedWindowAttribute) {
                title = window.title ?? ""
                result.processID = app.processIdentifier
                result.windowTitle = title
                if BrowserURLReader.isBrowser(bundleID: bundleID) {
                    url = urlReader.url(in: window)
                }
            }
        }
        result.blockedBy = ScreenPrivacy.reason(
            bundleID: bundleID,
            windowTitle: title,
            url: url,
            exclusions: exclusions
        )
        return result
    }
}
