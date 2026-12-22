import Foundation
import RecallCore
import ScreenCaptureKit

struct CaptureSurvey: Sendable {
    var exclusions: ExclusionList
    var unreadAddress: UnreadAddressPolicy = .leaveOut
    var recordingEvidence = false
    var detection: BrowserDetection = .shared
    var addresses = BrowserWindowAddresses()
    var records = WindowRecords()
    var windowServer = WindowServerProcess()
    var presence: AppPresence?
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
        let startedAt = ContinuousClock.now
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.everything()
        } catch {
            presence?.surveyFailed(at: startedAt)
            throw error
        }
        phase("reading windows")
        return (content, plan(of: content, listedAt: startedAt))
    }

    func plan(
        of content: SCShareableContent,
        listedAt time: ContinuousClock.Instant = .now
    ) -> CaptureFilterPlan {
        plan(
            apps: content.screenApps(detection: detection),
            windows: content.screenWindows(),
            listedAt: time
        )
    }

    func plan(
        apps listed: [ScreenApp],
        windows: [ScreenWindow],
        listedAt time: ContinuousClock.Instant
    ) -> CaptureFilterPlan {
        let apps = identified(listed, windows: windows)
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
        let plan = CaptureFilterPlan.make(
            apps: apps,
            windows: windows,
            exclusions: exclusions,
            ownProcessID: ownProcessID,
            ownBundleID: ownBundleID,
            browserReads: reads,
            titleReads: titleReads,
            unreadAddress: unreadAddress,
            recordingEvidence: recordingEvidence,
            ownWindows: ownWindows.streamed(among: windows, ownProcessID: ownProcessID)
        )
        presence?.surveyed(
            AppPresence.Survey(
                apps: apps,
                windows: windows,
                exceptedWindowIDs: plan.exceptedWindowIDs,
                browserReads: reads,
                titleReads: titleReads
            ),
            at: time
        )
        return plan
    }

    func newPresence() -> AppPresence {
        AppPresence(
            exclusions: exclusions,
            ownProcessID: ownProcessID,
            ownBundleID: ownBundleID
        )
    }

    func identified(_ apps: [ScreenApp], windows: [ScreenWindow]) -> [ScreenApp] {
        guard recordingEvidence else { return apps }
        let shown = Set(windows.lazy.filter(\.isOnScreen).map(\.processID))
        return windowServer.naming(apps, shown: shown, exclusions: exclusions)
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
