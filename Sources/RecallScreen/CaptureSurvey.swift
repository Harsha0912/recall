import Foundation
import RecallCore
import ScreenCaptureKit

struct CaptureSurvey: Sendable {
    var exclusions: ExclusionList
    var addresses = BrowserWindowAddresses()
    var ownProcessID: Int32 = ProcessInfo.processInfo.processIdentifier
    var ownBundleID: String? = Bundle.main.bundleIdentifier

    func take() async throws -> (SCShareableContent, CaptureFilterPlan) {
        let content = try await SCShareableContent.everything()
        return (content, plan(of: content))
    }

    func plan(of content: SCShareableContent) -> CaptureFilterPlan {
        let apps = content.screenApps()
        let windows = content.screenWindows()
        let deadline = ContinuousClock.now + addresses.budget
        let titleReads = WindowTitleReads.live(
            windows: windows,
            processIDs: titledProcessIDs(apps: apps),
            deadline: min(deadline, ContinuousClock.now + WindowTitleReads.budget)
        )
        let browsers = Set(apps.filter(\.isBrowser).map(\.processID))
        let reads = addresses.reads(windows: windows, browserPIDs: browsers, deadline: deadline)
        return CaptureFilterPlan.make(
            apps: apps,
            windows: windows,
            exclusions: exclusions,
            ownProcessID: ownProcessID,
            ownBundleID: ownBundleID,
            browserReads: reads,
            titleReads: titleReads
        )
    }

    func titledProcessIDs(apps: [ScreenApp]) -> Set<Int32> {
        let leftOut = CaptureFilterPlan.leftOut(
            apps: apps,
            exclusions: exclusions,
            ownProcessID: ownProcessID,
            ownBundleID: ownBundleID
        )
        return Set(
            apps.filter { !$0.isBrowser && !leftOut.contains($0.processID) }.map(\.processID)
        )
    }
}
