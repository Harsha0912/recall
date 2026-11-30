import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit

/// Which apps system audio must not hear right now.
///
/// ScreenCaptureKit leaves out sound per app, not per window: there is no
/// way to keep a private window's sound out while keeping the rest of the
/// same browser. So a browser is silenced whole while any of its windows
/// is one the visual record leaves out: a private window, a blocked site,
/// or a page whose address cannot be read (including windows that are not
/// on screen). That is the fail-closed choice; DECISIONS.md says why.
public enum AudioPrivacySurvey {
    /// The bundle IDs to silence: every app on the exclusion list, plus
    /// every browser with a window the capture filter leaves out. Without
    /// Screen Recording or a window list, every browser is silenced.
    public static func appsToSilence(exclusions: ExclusionList) async -> Set<String> {
        guard CGPreflightScreenCaptureAccess(),
            let content = try? await SCShareableContent.everything()
        else {
            return exclusions.bundleIDs.union(BrowserURLReader.browserBundleIDs)
        }
        let windows = content.screenWindows()
        let browsers = Set(
            content.applications
                .filter { BrowserURLReader.isBrowser(bundleID: $0.bundleIdentifier) }
                .map(\.processID)
        )
        let urls = BrowserWindowAddresses().read(windows: windows, browserPIDs: browsers)
        let plan = content.capturePlan(exclusions: exclusions, browserURLs: urls)
        return silenced(
            plan: plan,
            windows: windows,
            bundleIDs: Dictionary(
                content.applications.map { ($0.processID, $0.bundleIdentifier) },
                uniquingKeysWith: { first, _ in first }
            ),
            exclusions: exclusions
        )
    }

    /// The plain rule behind `appsToSilence`, for tests.
    static func silenced(
        plan: CaptureFilterPlan,
        windows: [ScreenWindow],
        bundleIDs: [Int32: String],
        exclusions: ExclusionList
    ) -> Set<String> {
        var silenced = exclusions.bundleIDs
        for window in windows
        where plan.browserProcessIDs.contains(window.processID)
            && plan.exceptedWindowIDs.contains(window.windowID)
        {
            if let bundleID = bundleIDs[window.processID] {
                silenced.insert(bundleID)
            }
        }
        return silenced
    }
}
