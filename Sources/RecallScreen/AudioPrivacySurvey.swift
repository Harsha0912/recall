import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit

public struct AudioPrivacy: Equatable, Sendable {
    public var excludedBundleIDs: Set<String>
    public var doubt: AudioDoubt?

    public var browserInDoubt: Bool { doubt != nil }
}

public enum AudioDoubt: Equatable, Sendable, Comparable {
    case privateWindow(app: String)
    case blockedSite(app: String)
    case noAccessibility
    case unreadWindow(app: String)
    case noWindowList

    public var reason: String {
        switch self {
        case .privateWindow(let app): "a private window in \(app)"
        case .blockedSite(let app): "a blocked site in \(app)"
        case .noAccessibility: "Accessibility is not granted"
        case .unreadWindow(let app): "a \(app) window that could not be read"
        case .noWindowList: "the window list could not be read"
        }
    }
}

public enum AudioPrivacySurvey {
    public static func current(exclusions: ExclusionList) async -> AudioPrivacy {
        guard CGPreflightScreenCaptureAccess(),
            let content = try? await SCShareableContent.everything()
        else {
            return AudioPrivacy(excludedBundleIDs: exclusions.bundleIDs, doubt: .noWindowList)
        }
        let apps = content.applications.map {
            ScreenApp(
                processID: $0.processID,
                bundleID: $0.bundleIdentifier,
                name: $0.applicationName
            )
        }
        let windows = content.screenWindows()
        let browsers = Set(
            apps.filter { BrowserURLReader.isBrowser(bundleID: $0.bundleID) }.map(\.processID)
        )
        let reads = BrowserWindowAddresses().reads(windows: windows, browserPIDs: browsers)
        return privacy(apps: apps, windows: windows, reads: reads, exclusions: exclusions)
    }

    static func privacy(
        apps: [ScreenApp],
        windows: [ScreenWindow],
        reads: BrowserWindowReads,
        exclusions: ExclusionList
    ) -> AudioPrivacy {
        var browsers: [Int32: ScreenApp] = [:]
        for app in apps
        where BrowserURLReader.isBrowser(bundleID: app.bundleID)
            && exclusions.exclusionReason(bundleID: app.bundleID, windowTitle: "", url: nil) == nil
        {
            browsers[app.processID] = app
        }
        let doubts = windows.compactMap { window -> AudioDoubt? in
            guard let app = browsers[window.processID] else { return nil }
            return doubt(about: window, in: app, reads: reads, exclusions: exclusions)
        }
        return AudioPrivacy(excludedBundleIDs: exclusions.bundleIDs, doubt: doubts.min())
    }

    private static func doubt(
        about window: ScreenWindow,
        in app: ScreenApp,
        reads: BrowserWindowReads,
        exclusions: ExclusionList
    ) -> AudioDoubt? {
        let name = app.name.isEmpty ? app.bundleID : app.name
        let address = reads.addresses[window.windowID] ?? reads.sourceViews[window.windowID]
        switch exclusions.exclusionReason(
            bundleID: app.bundleID,
            windowTitle: window.title,
            url: address
        ) {
        case .privateWindow: return .privateWindow(app: name)
        case .some: return .blockedSite(app: name)
        case nil: break
        }
        let unread =
            reads.unreadable.contains(window.windowID)
            || (address == nil && !reads.internalPages.contains(window.windowID)
                && window.mayShowAPage)
        guard unread else { return nil }
        return reads.trusted ? .unreadWindow(app: name) : .noAccessibility
    }
}
