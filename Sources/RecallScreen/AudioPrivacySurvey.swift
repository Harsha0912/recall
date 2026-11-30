import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit

/// What system audio may hear, judged with the same window checks as the
/// visual record.
public struct AudioPrivacy: Equatable, Sendable {
    /// Apps on the exclusion list, left out one by one.
    public var excludedBundleIDs: Set<String>
    /// A browser has a window the visual record leaves out: a private
    /// window, a blocked site, or a page whose address cannot be read
    /// (including windows that are not on screen).
    public var browserInDoubt: Bool
}

public enum AudioPrivacySurvey {
    public static func current(exclusions: ExclusionList) async -> AudioPrivacy {
        guard CGPreflightScreenCaptureAccess(),
            let content = try? await SCShareableContent.everything()
        else {
            return AudioPrivacy(excludedBundleIDs: exclusions.bundleIDs, browserInDoubt: true)
        }
        let apps = content.applications.map {
            ScreenApp(processID: $0.processID, bundleID: $0.bundleIdentifier)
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
        var browsers: [Int32: String] = [:]
        for app in apps
        where BrowserURLReader.isBrowser(bundleID: app.bundleID)
            && exclusions.exclusionReason(bundleID: app.bundleID, windowTitle: "", url: nil) == nil
        {
            browsers[app.processID] = app.bundleID
        }
        let inDoubt = windows.contains { window in
            guard let bundleID = browsers[window.processID] else { return false }
            if reads.unreadable.contains(window.windowID) { return true }
            let address = reads.addresses[window.windowID]
            if address == nil && window.isNormal { return true }
            return exclusions.exclusionReason(
                bundleID: bundleID,
                windowTitle: window.title,
                url: address
            ) != nil
        }
        return AudioPrivacy(excludedBundleIDs: exclusions.bundleIDs, browserInDoubt: inDoubt)
    }
}
