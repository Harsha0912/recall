import AppKit
import ApplicationServices
import RecallCore

public struct AccessibilityReader: ScreenSnapshotProvider {
    public enum ReadError: Error, Equatable {
        case notTrusted
    }

    public static let messagingTimeout: Float = 0.25

    private let list: LiveExclusions
    public var exclusions: ExclusionList { list.current }
    public var walker: TextWalker
    public var detection: BrowserDetection
    public var urlReader: BrowserURLReader
    public let textReuse: IdleTextReuse
    package var verification: BrowserReadCounts?
    private let documentRequests = ChromeDocumentRequests()
    private let longWindow = LongWindow()

    public init(
        exclusions: ExclusionList = .defaults,
        live: LiveExclusions? = nil,
        walker: TextWalker = TextWalker(),
        urlReader: BrowserURLReader = BrowserURLReader(),
        detection: BrowserDetection = .shared,
        textReuse: IdleTextReuse = IdleTextReuse()
    ) {
        list = live ?? LiveExclusions(exclusions)
        self.walker = walker
        self.urlReader = urlReader
        self.detection = detection
        self.textReuse = textReuse
    }

    public static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    public func snapshot() throws -> ScreenSnapshot? {
        guard Self.isTrusted else {
            throw ReadError.notTrusted
        }
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return nil
        }
        return snapshot(of: app)
    }

    public func frontWindow() throws -> ScreenSnapshot? {
        guard Self.isTrusted else {
            throw ReadError.notTrusted
        }
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return nil
        }
        return readWindow(of: app) { window, _, initial in
            var snapshot = initial
            let listed = exclusions.exclusionReason(
                bundleID: snapshot.bundleID,
                windowTitle: snapshot.windowTitle,
                url: nil
            )
            if snapshot.isBrowser == true, listed == nil {
                snapshot.url = urlReader.url(in: window)
            }
            return snapshot
        }
    }

    func snapshot(of app: NSRunningApplication) -> ScreenSnapshot? {
        readWindow(of: app) { window, appElement, snapshot in
            readContent(
                in: window,
                snapshot: snapshot,
                launchDate: snapshot.bundleID == "com.google.Chrome" ? app.launchDate : nil
            ) {
                guard app.isActive, !app.isTerminated else { return .invalidUIElement }
                self.verification?.record(.documentRequested)
                return AXUIElementSetAttributeValue(
                    appElement,
                    "AXEnhancedUserInterface" as CFString,
                    kCFBooleanTrue
                )
            }
        }
    }

    public var isRecallInFront: Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        return app.processIdentifier == ProcessInfo.processInfo.processIdentifier
            || app.bundleIdentifier.map(Self.isRecall) == true
    }

    static let recallBundleID = "io.github.harsha0912.recall"

    package static func isRecall(bundleID: String) -> Bool {
        bundleID.caseInsensitiveCompare(recallBundleID) == .orderedSame
    }

    private func readWindow(
        of app: NSRunningApplication,
        read: (AXElementNode, AXUIElement, ScreenSnapshot) -> ScreenSnapshot
    ) -> ScreenSnapshot? {
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
            let bundleID = app.bundleIdentifier, !Self.isRecall(bundleID: bundleID)
        else {
            return nil
        }

        Self.setGlobalMessagingTimeout()
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, Self.messagingTimeout)
        Self.turnOnWebAccessibility(appElement)

        guard let window = AXElementNode(element: appElement).node(kAXFocusedWindowAttribute)
        else {
            return nil
        }

        let appName = app.localizedName ?? bundleID
        return Self.readWithSteadyTitle(
            title: { window.readString(kAXTitleAttribute) },
            discard: { forgetLastRead() },
            read: { windowTitle in
                var snapshot = ScreenSnapshot(
                    appName: appName,
                    bundleID: bundleID,
                    windowTitle: windowTitle,
                    text: "",
                    capturedAt: Date(),
                    window: window.frame.map {
                        WindowPlace(processID: app.processIdentifier, frame: $0, title: windowTitle)
                    }
                )

                let isBrowser =
                    detection.screenKind(processID: app.processIdentifier, bundleID: bundleID)
                    == .browser
                snapshot.isBrowser = isBrowser
                return read(window, appElement, snapshot)
            }
        )
    }

    static func readWithSteadyTitle(
        title readTitle: () -> AttributeRead,
        discard: () -> Void = {},
        read: (String) -> ScreenSnapshot
    ) -> ScreenSnapshot? {
        for _ in 0..<2 {
            guard let before = windowTitle(from: readTitle()) else {
                discard()
                return nil
            }
            let snapshot = read(before)
            if windowTitle(from: readTitle()) == before {
                return snapshot
            }
            discard()
        }
        return nil
    }

    func readContent<Node: AccessibilityNode>(
        in window: Node,
        snapshot initial: ScreenSnapshot,
        launchDate: Date? = nil,
        requestDocument: (() -> AXError)? = nil
    ) -> ScreenSnapshot {
        var snapshot = initial
        let bundleID = snapshot.bundleID
        let windowTitle = snapshot.windowTitle
        if snapshot.isBrowser == true { snapshot.pixelText = .blocked }
        if exclusions.exclusionReason(bundleID: bundleID, windowTitle: windowTitle, url: nil)
            != nil
        {
            return snapshot
        }
        var page: PageWalk?
        var uncertainPage = false
        if snapshot.isBrowser == true {
            let walk = urlReader.walk(in: window)
            page = walk
            snapshot.url = walk.page.address
            uncertainPage =
                walk.page == .unread || walk.readAddressField || walk.hitLimit
                || walk.uncertainAddress
            if uncertainPage { textReuse.forget() }
            if ScreenPrivacy.reason(
                bundleID: bundleID,
                windowTitle: windowTitle,
                url: snapshot.url,
                exclusions: exclusions,
                isBrowser: true
            ) != nil {
                return snapshot
            }
        }
        let reused = IdleTextReuse.Window(
            bundleID: bundleID,
            title: windowTitle,
            place: snapshot.window,
            url: snapshot.url
        )
        let counts = page == nil ? nil : verification
        if snapshot.window == nil { counts?.record(.noPlace) }
        if uncertainPage { counts?.record(.pageUncertain) }
        var reusedText = true
        let text = textReuse.text(in: reused) {
            reusedText = false
            longWindow.look(at: reused)
            guard let page, let address = snapshot.url else {
                return walker.walkText(from: window, memory: longWindow)
            }
            let result = walker.browserText(
                from: window,
                address: address,
                verification: counts,
                memory: longWindow
            )
            if result.interfaceOnly, bundleID == "com.google.Chrome",
                !page.hitLimit, !page.uncertainAddress, let requestDocument,
                let place = snapshot.window, place.processID > 0, place.title == windowTitle,
                !windowTitle.isEmpty, let url = URL(string: address),
                url.host()?.isEmpty == false, url.user == nil, url.password == nil
            {
                documentRequests.request(
                    for: place.processID,
                    launched: launchDate,
                    send: requestDocument
                )
            }
            guard !uncertainPage else {
                return (result.walk.text, true)
            }
            if result.canReadEmptyDocument, BrowserURLReader.isBrowser(bundleID: bundleID),
                let url = URL(string: address), url.host()?.isEmpty == false,
                url.user == nil, url.password == nil,
                let place = snapshot.window, place.processID > 0, !windowTitle.isEmpty,
                place.title == windowTitle, !place.frame.isEmpty, !place.frame.isInfinite,
                place.frame.origin.x.isFinite, place.frame.origin.y.isFinite,
                place.frame.size.width.isFinite, place.frame.size.height.isFinite
            {
                snapshot.pixelText = .emptyDocument
                counts?.record(.eligible)
            }
            return result.walk
        }
        if reusedText { counts?.record(.cached) }
        snapshot.text = text
        snapshot.isNewestPart = longWindow.tookNewest
        return snapshot
    }

    public func forgetLastRead() {
        textReuse.forget()
        longWindow.reset()
    }

    static func windowTitle(from read: AttributeRead) -> String? {
        switch read {
        case .value(let title):
            return title
        case .missing:
            return ""
        case .failed:
            return nil
        }
    }

    private static func setGlobalMessagingTimeout() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), messagingTimeout)
    }

    private static func turnOnWebAccessibility(_ appElement: AXUIElement) {
        AXUIElementSetAttributeValue(
            appElement,
            "AXManualAccessibility" as CFString,
            kCFBooleanTrue
        )
    }
}

final class ChromeDocumentRequests: @unchecked Sendable {
    private struct Attempt {
        let launched: Date?
        var retryAfter: ContinuousClock.Instant?
    }

    private let lock = NSLock()
    private var attempts: [Int32: Attempt] = [:]

    @discardableResult
    func request(
        for processID: Int32,
        launched: Date?,
        at now: ContinuousClock.Instant = .now,
        send: () -> AXError
    ) -> Bool {
        let first = Attempt(launched: launched)
        let admission: Attempt? = lock.withLock {
            if let prior = attempts[processID] {
                if let launched, let previous = prior.launched, launched > previous {
                    attempts[processID] = first
                    return first
                }
                guard prior.launched == launched, let retry = prior.retryAfter, now >= retry
                else { return nil }
                attempts[processID] = first
                return prior
            }
            attempts[processID] = first
            return first
        }
        guard let admission else { return false }
        let result = send()
        if result == .invalidUIElement, admission.retryAfter == nil {
            lock.withLock {
                if attempts[processID]?.launched == launched {
                    attempts[processID]?.retryAfter = now + .seconds(60)
                }
            }
        }
        return true
    }
}
