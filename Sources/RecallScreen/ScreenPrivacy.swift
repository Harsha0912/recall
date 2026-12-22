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

public enum FrontWindowVerdict: Equatable, Sendable {
    case eligible
    case localOnly(windowID: UInt32, app: String?)
    case excluded(FrontWindowBlock)

    public var visibility: CaptureVisibility? {
        switch self {
        case .eligible: .eligible
        case .localOnly(let windowID, _): .localOnly(windowIDs: [windowID])
        case .excluded: nil
        }
    }

    static func refusal(of frame: ScreenFrame, unreadAddress: UnreadAddressPolicy)
        -> FrontWindowVerdict?
    {
        unreadAddress == .leaveOut && frame.visibility.isLocalOnly ? .excluded(.unreadAddress) : nil
    }

    public var failSafeBlock: FrontWindowBlock? {
        switch self {
        case .eligible: nil
        case .localOnly(_, let app): FrontWindowBlock(reason: .browserURLUnavailable, app: app)
        case .excluded(let block): block
        }
    }
}

public protocol FrontWindowCheck: Sendable {
    func block(for frame: ScreenFrame) -> FrontWindowBlock?
    func verdict(for frame: ScreenFrame, unreadAddress: UnreadAddressPolicy) -> FrontWindowVerdict
}

extension FrontWindowCheck {
    public func verdict(for frame: ScreenFrame, unreadAddress: UnreadAddressPolicy)
        -> FrontWindowVerdict
    {
        FrontWindowVerdict.refusal(of: frame, unreadAddress: unreadAddress)
            ?? block(for: frame).map(FrontWindowVerdict.excluded) ?? .eligible
    }

    func checked(
        _ frame: ScreenFrame,
        unreadAddress: UnreadAddressPolicy,
        capturedWhileAway: Bool
    ) -> CheckedFrame {
        let front = verdict(for: frame, unreadAddress: unreadAddress)
        var checked = CheckedFrame(
            frame: frame,
            blockedBy: nil,
            blockedApp: nil,
            capturedWhileAway: capturedWhileAway
        )
        guard let visibility = front.visibility else {
            checked.blockedBy = front.failSafeBlock?.reason
            checked.blockedApp = front.failSafeBlock?.app
            return checked
        }
        let merged = frame.visibility.merged(with: visibility)
        if merged.isLocalOnly, unreadAddress == .leaveOut {
            checked.blockedBy = .browserURLUnavailable
        } else {
            checked.frame.visibility = merged
        }
        return checked
    }
}

extension FrontWindowBlock {
    static let unreadAddress = FrontWindowBlock(reason: .browserURLUnavailable, app: nil)
}

public struct NoFrontWindowCheck: FrontWindowCheck {
    public init() {}

    public func block(for frame: ScreenFrame) -> FrontWindowBlock? {
        frame.visibility.isLocalOnly ? .unreadAddress : nil
    }

    public func verdict(for frame: ScreenFrame, unreadAddress: UnreadAddressPolicy)
        -> FrontWindowVerdict
    {
        FrontWindowVerdict.refusal(of: frame, unreadAddress: unreadAddress) ?? .eligible
    }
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
    var page: BrowserPage?

    var url: String? { page?.address }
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
        verdict(
            windows: windows,
            ownProcessID: ownProcessID,
            filter: filter,
            exclusions: exclusions,
            unreadAddress: .leaveOut,
            app: app,
            read: read,
            arrived: arrived
        ).failSafeBlock
    }

    static func verdict(
        windows: [OnScreenWindow],
        ownProcessID: Int32,
        filter: FilterInEffect?,
        exclusions: ExclusionList,
        unreadAddress: UnreadAddressPolicy,
        app: (Int32) -> FrontApp?,
        read: (FrontApp, OnScreenWindow) -> FrontWindowRead?,
        arrived: FrontWindowStamp? = nil,
        display: CGRect? = nil
    ) -> FrontWindowVerdict {
        let front = frontWindow(in: windows, ownProcessID: ownProcessID)
        if let arrived, arrived != FrontWindowStamp(front) {
            let name = front.flatMap { app($0.processID)?.name }
            return .excluded(FrontWindowBlock(reason: .frontWindowChanged, app: name))
        }
        guard let front else { return .eligible }
        let isHidden =
            filter?.hides(windowID: front.windowID, processID: front.processID) == true
        guard !isHidden || isEmpty(display, behind: front, in: windows, filter: filter) else {
            return .eligible
        }
        guard let owner = app(front.processID) else {
            return .excluded(FrontWindowBlock(reason: .unidentifiedApp, app: nil))
        }
        let block = { (reason: ExclusionReason) in
            FrontWindowVerdict.excluded(FrontWindowBlock(reason: reason, app: owner.name))
        }
        if let reason = exclusions.exclusionReason(
            bundleID: owner.bundleID,
            windowTitle: "",
            url: nil
        ) {
            return block(reason)
        }
        let seen = read(owner, front)
        guard
            let reason = ScreenPrivacy.reason(
                bundleID: owner.bundleID,
                windowTitle: seen?.title ?? front.title,
                url: seen?.url,
                exclusions: exclusions,
                isBrowser: owner.isBrowser
            )
        else { return isHidden ? block(.frontWindowChanged) : .eligible }
        guard !isHidden, reason == .browserURLUnavailable, unreadAddress == .keepLocalOnly,
            let seen,
            seen.page == .unread,
            BrowserWindowAddresses.titleMatches(accessibility: seen.title, windowList: front.title),
            !ScreenPrivacy.isAlwaysPrivate(bundleID: owner.bundleID, exclusions: exclusions)
        else { return block(reason) }
        return .localOnly(windowID: front.windowID, app: owner.name)
    }

    private static func isEmpty(
        _ display: CGRect?,
        behind front: OnScreenWindow,
        in windows: [OnScreenWindow],
        filter: FilterInEffect?
    ) -> Bool {
        guard let display, let filter, front.frame.intersects(display) else { return false }
        return !windows.contains { window in
            window.frame.intersects(display)
                && !filter.hides(windowID: window.windowID, processID: window.processID)
                && (filter.ownWindowIDs.contains(window.windowID) || window.mayHoldContent)
        }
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
        verdict(for: frame, unreadAddress: .leaveOut).failSafeBlock
    }

    public func verdict(for frame: ScreenFrame, unreadAddress: UnreadAddressPolicy)
        -> FrontWindowVerdict
    {
        if let refused = FrontWindowVerdict.refusal(of: frame, unreadAddress: unreadAddress) {
            return refused
        }
        return FrontWindowJudge.verdict(
            windows: OnScreenWindow.all(),
            ownProcessID: ProcessInfo.processInfo.processIdentifier,
            filter: frame.filter,
            exclusions: exclusions,
            unreadAddress: unreadAddress,
            app: { Self.app(processID: $0, detection: detection) },
            read: read(_:window:),
            arrived: frame.arrivedFront,
            display: frame.front?.display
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
        let isFront = { (candidate: AXElementNode) in
            candidate.frame.map { BrowserWindowAddresses.isSamePlace($0, window.frame) } ?? false
        }
        let focused = root.node(kAXFocusedWindowAttribute).flatMap { isFront($0) ? $0 : nil }
        let match = focused ?? root.nodes(kAXWindowsAttribute).first(where: isFront)
        guard let match else { return nil }
        return FrontWindowRead(
            title: match.title ?? "",
            page: app.isBrowser ? urlReader.page(in: match) : nil
        )
    }
}
