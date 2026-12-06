import AppKit
import ApplicationServices
import RecallCore

public struct AccessibilityReader: ScreenSnapshotProvider {
    public enum ReadError: Error, Equatable {
        case notTrusted
    }

    public static let messagingTimeout: Float = 0.25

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

    public static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public static func requestPermission() -> Bool {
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

    func snapshot(of app: NSRunningApplication) -> ScreenSnapshot? {
        guard let bundleID = app.bundleIdentifier else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, Self.messagingTimeout)
        Self.turnOnWebAccessibility(appElement)

        guard let window = AXElementNode(element: appElement).node(kAXFocusedWindowAttribute)
        else {
            return nil
        }

        let appName = app.localizedName ?? bundleID
        let windowTitle = window.title ?? ""
        var snapshot = ScreenSnapshot(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            text: "",
            capturedAt: Date()
        )

        let isBrowser = BrowserDetection.shared.isBrowser(
            bundleID: bundleID,
            bundleURL: app.bundleURL
        )
        snapshot.isBrowser = isBrowser
        if exclusions.exclusionReason(bundleID: bundleID, windowTitle: windowTitle, url: nil)
            != nil
        {
            return snapshot
        }

        if isBrowser {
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

    private static func turnOnWebAccessibility(_ appElement: AXUIElement) {
        AXUIElementSetAttributeValue(
            appElement,
            "AXManualAccessibility" as CFString,
            kCFBooleanTrue
        )
    }
}
