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

/// Checks which sound system audio must not record right now.
///
/// ScreenCaptureKit leaves out sound per app, not per window, and a browser
/// plays from helper processes it does not even list. So while any browser
/// window is in doubt, system audio must hear nothing at all. That is the
/// fail-closed choice; DECISIONS.md says why and what it costs.
public enum AudioPrivacySurvey {
    /// The exclusion list's apps, and whether a browser is in doubt.
    /// Without Screen Recording or a window list, every browser is.
    public static func current(exclusions: ExclusionList) async -> AudioPrivacy {
        guard CGPreflightScreenCaptureAccess(),
            let content = try? await SCShareableContent.everything()
        else {
            return AudioPrivacy(excludedBundleIDs: exclusions.bundleIDs, browserInDoubt: true)
        }
        let windows = content.screenWindows()
        let browsers = Set(
            content.applications
                .filter { BrowserURLReader.isBrowser(bundleID: $0.bundleIdentifier) }
                .map(\.processID)
        )
        let urls = BrowserWindowAddresses().read(windows: windows, browserPIDs: browsers)
        let plan = content.capturePlan(exclusions: exclusions, browserURLs: urls)
        return privacy(plan: plan, windows: windows, exclusions: exclusions)
    }

    /// The plain rule behind `current`, for tests.
    static func privacy(
        plan: CaptureFilterPlan,
        windows: [ScreenWindow],
        exclusions: ExclusionList
    ) -> AudioPrivacy {
        let inDoubt = windows.contains { window in
            plan.browserProcessIDs.contains(window.processID)
                && plan.exceptedWindowIDs.contains(window.windowID)
        }
        return AudioPrivacy(excludedBundleIDs: exclusions.bundleIDs, browserInDoubt: inDoubt)
    }
}
