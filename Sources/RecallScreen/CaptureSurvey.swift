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
        let browsers = Set(
            content.applications
                .filter { BrowserURLReader.isBrowser(bundleID: $0.bundleIdentifier) }
                .map(\.processID)
        )
        let reads = addresses.reads(windows: content.screenWindows(), browserPIDs: browsers)
        return content.capturePlan(
            exclusions: exclusions,
            browserReads: reads,
            ownProcessID: ownProcessID,
            ownBundleID: ownBundleID
        )
    }
}
