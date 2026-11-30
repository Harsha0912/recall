import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit

public struct AudioPrivacy: Equatable, Sendable {
    public var excludedBundleIDs: Set<String>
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
