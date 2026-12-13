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
        return isAlwaysPrivate(bundleID: bundleID, exclusions: exclusions) ? .privateWindow : nil
    }

    public static func isAlwaysPrivate(bundleID: String, exclusions: ExclusionList) -> Bool {
        !exclusions.recordsPrivateWindows && isAlwaysPrivate(bundleID: bundleID)
    }

    public static let alwaysPrivateBundleIDs: Set<String> = [
        "org.torproject.torbrowser", "net.mullvad.mullvadbrowser",
    ]

    public static func isAlwaysPrivate(bundleID: String) -> Bool {
        alwaysPrivateBundleIDs.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
    }
}

public struct FrontWindowBlock: Equatable, Sendable {
    public var reason: ExclusionReason
    public var app: String?

    public init(reason: ExclusionReason, app: String?) {
        self.reason = reason
        self.app = app
    }
}

public protocol FrontWindowCheck: Sendable {
    func block(for frame: ScreenFrame) -> FrontWindowBlock?
}

public struct NoFrontWindowCheck: FrontWindowCheck {
    public init() {}
    public func block(for frame: ScreenFrame) -> FrontWindowBlock? { nil }
}

struct FrontApp: Equatable, Sendable {
    var processID: Int32
    var bundleID: String
    var name: String?
    var isBrowser: Bool
}

struct FrontWindowStamp: Equatable, Sendable {
    var windowID: UInt32
    var title: String

    init(windowID: UInt32, title: String) {
        self.windowID = windowID
        self.title = title
    }

    init(_ window: OnScreenWindow?) {
        windowID = window?.windowID ?? kCGNullWindowID
        title = window?.title ?? ""
    }
}

struct FrontWindowRead: Equatable, Sendable {
    var title: String
    var url: String?
}

enum FrontWindowJudge {
    static func frontWindow(in windows: [OnScreenWindow], ownProcessID: Int32) -> OnScreenWindow? {
        windows.first { window in
            window.layer == 0 && window.processID != ownProcessID
                && window.frame.width >= ScreenWindow.normalMinimumSide
                && window.frame.height >= ScreenWindow.normalMinimumSide
        }
    }

    static func block(
        windows: [OnScreenWindow],
        ownProcessID: Int32,
        filter: FilterInEffect?,
        exclusions: ExclusionList,
        app: (Int32) -> FrontApp?,
        read: (FrontApp, OnScreenWindow) -> FrontWindowRead?,
        arrived: FrontWindowStamp? = nil
    ) -> FrontWindowBlock? {
        let front = frontWindow(in: windows, ownProcessID: ownProcessID)
        if let arrived, arrived != FrontWindowStamp(front) {
            let name = front.flatMap { app($0.processID)?.name }
            return FrontWindowBlock(reason: .frontWindowChanged, app: name)
        }
        guard let front,
            filter?.hides(windowID: front.windowID, processID: front.processID) != true
        else { return nil }
        guard let owner = app(front.processID) else {
            return FrontWindowBlock(reason: .unidentifiedApp, app: nil)
        }
        let block = { (reason: ExclusionReason) in FrontWindowBlock(reason: reason, app: owner.name)
        }
        if let reason = exclusions.exclusionReason(
            bundleID: owner.bundleID,
            windowTitle: "",
            url: nil
        ) {
            return block(reason)
        }
        let seen = read(owner, front)
        return ScreenPrivacy.reason(
            bundleID: owner.bundleID,
            windowTitle: seen?.title ?? front.title,
            url: seen?.url,
            exclusions: exclusions,
            isBrowser: owner.isBrowser
        ).map(block)
    }
}

public struct AccessibilityFrontWindowCheck: FrontWindowCheck {
    public var exclusions: ExclusionList
    public var detection: BrowserDetection
    public var urlReader: BrowserURLReader

    public init(
        exclusions: ExclusionList,
        urlReader: BrowserURLReader = BrowserURLReader(),
        detection: BrowserDetection = .shared
    ) {
        self.exclusions = exclusions
        self.urlReader = urlReader
        self.detection = detection
    }

    public func block(for frame: ScreenFrame) -> FrontWindowBlock? {
        FrontWindowJudge.block(
            windows: OnScreenWindow.all(),
            ownProcessID: ProcessInfo.processInfo.processIdentifier,
            filter: frame.filter,
            exclusions: exclusions,
            app: { Self.app(processID: $0, detection: detection) },
            read: read(_:window:),
            arrived: frame.arrivedFront
        )
    }

    static func app(processID: Int32, detection: BrowserDetection = .shared) -> FrontApp? {
        guard let running = NSRunningApplication(processIdentifier: processID),
            let bundleID = running.bundleIdentifier
        else { return nil }
        return FrontApp(
            processID: processID,
            bundleID: bundleID,
            name: running.localizedName,
            isBrowser: detection.kind(processID: processID, bundleID: bundleID)
                == .browser
        )
    }

    func read(_ app: FrontApp, window: OnScreenWindow) -> FrontWindowRead? {
        guard AccessibilityReader.isTrusted else { return nil }
        let appElement = AXUIElementCreateApplication(app.processID)
        AXUIElementSetMessagingTimeout(appElement, AccessibilityReader.messagingTimeout)
        let root = AXElementNode(element: appElement)
        let focused = root.node(kAXFocusedWindowAttribute).map { [$0] } ?? []
        let candidates = focused + root.nodes(kAXWindowsAttribute)
        guard
            let match = candidates.first(where: { candidate in
                candidate.frame.map { BrowserWindowAddresses.isSamePlace($0, window.frame) }
                    ?? false
            })
        else { return nil }
        return FrontWindowRead(
            title: match.title ?? "",
            url: app.isBrowser ? urlReader.url(in: match) : nil
        )
    }
}
