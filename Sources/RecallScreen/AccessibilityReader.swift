import AppKit
import ApplicationServices
import RecallCore

/// Reads the front window through the macOS accessibility API.
///
/// This needs the Accessibility permission (System Settings, Privacy &
/// Security, Accessibility). Accessibility text is exact and costs far less
/// than taking a screenshot and running OCR on it.
public struct AccessibilityReader: ScreenSnapshotProvider {
    public enum ReadError: Error, Equatable {
        /// The app has not been given the Accessibility permission yet.
        case notTrusted
    }

    /// How long one question to another app may take before we give up on
    /// it. The default is six seconds, far too long for a capture loop, and a
    /// frozen app would stall every snapshot.
    public static let messagingTimeout: Float = 0.25

    /// Apps and windows to skip. We check them before reading any text, so we
    /// never even read a password manager's window into memory.
    public var exclusions: ExclusionList
    public var walker: TextWalker
    public var urlReader: BrowserURLReader

    public init(
        exclusions: ExclusionList = .defaults,
        walker: TextWalker = TextWalker(),
        urlReader: BrowserURLReader = BrowserURLReader()
    ) {
        self.exclusions = exclusions
        self.walker = walker
        self.urlReader = urlReader
    }

    /// True when this process has the Accessibility permission.
    public static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Shows the system dialog that sends the user to the Accessibility
    /// settings, if the permission is missing. Returns whether it is granted.
    @discardableResult
    public static func requestPermission() -> Bool {
        // The key is `kAXTrustedCheckOptionPrompt`. We spell it out because
        // Swift 6 rejects that global as unsafe to share between threads.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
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

    /// Reads the focused window of `app`. Split out from `snapshot()` so the
    /// live test can read a browser that is not in front.
    func snapshot(of app: NSRunningApplication) -> ScreenSnapshot? {
        guard let bundleID = app.bundleIdentifier else {
            return nil
        }

        Self.setGlobalMessagingTimeout()
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        Self.turnOnWebAccessibility(appElement)

        guard let window = AXElementNode(element: appElement).node(kAXFocusedWindowAttribute)
        else {
            return nil
        }

        // Without the title we cannot tell whether this is a private window,
        // so when the read fails, for example because the app did not answer
        // in time, read nothing at all.
        guard let windowTitle = Self.windowTitle(from: window.readString(kAXTitleAttribute))
        else {
            return nil
        }

        let appName = app.localizedName ?? bundleID
        var snapshot = ScreenSnapshot(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            text: "",
            capturedAt: Date()
        )

        // Stop before reading text or the URL when the app or the private
        // window is excluded. The pipeline drops the snapshot later anyway.
        if exclusions.exclusionReason(bundleID: bundleID, windowTitle: windowTitle, url: nil)
            != nil
        {
            return snapshot
        }

        // For a browser, read the address first. If it is unknown or blocked,
        // the pipeline drops the snapshot, so do not read the page text at all.
        if BrowserURLReader.isBrowser(bundleID: bundleID) {
            snapshot.url = urlReader.url(in: window)
            let reason = exclusions.exclusionReason(
                bundleID: bundleID,
                windowTitle: windowTitle,
                url: snapshot.url
            )
            if snapshot.url == nil || reason != nil {
                return snapshot
            }
        }
        snapshot.text = walker.collectText(from: window)
        return snapshot
    }

    /// The window title to use, or nil when reading it failed. A window that
    /// really has no title gets an empty string.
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

    /// Sets `messagingTimeout` for every accessibility element this process
    /// reads. A timeout set on one element covers only that element, not
    /// the windows and children we read from it, so those would still wait
    /// six seconds each on a frozen app. Setting it on the system-wide
    /// element makes it the default for all of them. The call is cheap and
    /// does not talk to any other app, so we repeat it on every snapshot.
    private static func setGlobalMessagingTimeout() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), messagingTimeout)
    }

    /// Chrome and apps built on Electron only build their web page tree when
    /// they think a screen reader is running. This attribute tells them to
    /// build it. Apps that do not know it ignore it, so we set it on every app.
    private static func turnOnWebAccessibility(_ appElement: AXUIElement) {
        AXUIElementSetAttributeValue(
            appElement,
            "AXManualAccessibility" as CFString,
            kCFBooleanTrue
        )
    }
}
