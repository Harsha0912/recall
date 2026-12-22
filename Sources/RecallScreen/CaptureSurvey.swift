import Foundation
import RecallCore
import ScreenCaptureKit

struct CaptureSurvey: Sendable {
    var exclusions: ExclusionList
    var unreadAddress: UnreadAddressPolicy = .leaveOut
    var recordingEvidence = false
    var checkedBrowserWindows = false
    var detection: BrowserDetection = .shared
    var addresses = BrowserWindowAddresses()
    var records = WindowRecords()
    var ownProcessID: Int32 = ProcessInfo.processInfo.processIdentifier
    var processBundleID: String? = Bundle.main.bundleIdentifier
    var ownWindows = OwnWindows.shared

    var ownBundleID: String {
        guard let processBundleID, !processBundleID.isEmpty else {
            return AccessibilityReader.recallBundleID
        }
        return processBundleID
    }

    func take(
        phase: (String) -> Void = { _ in }
    ) async throws -> (SCShareableContent, CaptureFilterPlan) {
        phase("window list")
        let content = try await SCShareableContent.everything()
        phase("reading windows")
        return (content, plan(of: content))
    }

    func plan(of content: SCShareableContent) -> CaptureFilterPlan {
        let apps = content.screenApps(detection: detection)
        let windows = content.screenWindows()
        let deadline = ContinuousClock.now + addresses.budget
        let titleReads = WindowTitleReads.recorded(
            windows: windows,
            processIDs: titledProcessIDs(apps: apps),
            records: records,
            deadline: min(deadline, ContinuousClock.now + WindowTitleReads.budget)
        )
        let reads = addresses.recordedReads(
            windows: windows,
            browserPIDs: Set(apps.filter(\.isBrowser).map(\.processID)),
            records: records,
            deadline: deadline
        )
        return CaptureFilterPlan.make(
            apps: apps,
            windows: windows,
            exclusions: exclusions,
            ownProcessID: ownProcessID,
            ownBundleID: ownBundleID,
            browserReads: reads,
            titleReads: titleReads,
            unreadAddress: unreadAddress,
            recordingEvidence: recordingEvidence,
            ownWindows: ownWindows.streamed(among: windows, ownProcessID: ownProcessID),
            checkedBrowserWindows: checkedBrowserWindows
        )
    }

    func titledProcessIDs(apps: [ScreenApp]) -> Set<Int32> {
        guard !exclusions.recordsPrivateWindows else { return [] }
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
