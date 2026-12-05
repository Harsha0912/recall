import Darwin
import Foundation
import RecallCore
import ScreenCaptureKit

extension SCShareableContent {
    static func everything() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    func capturePlan(
        exclusions: ExclusionList,
        browserReads: BrowserWindowReads = BrowserWindowReads(),
        ownProcessID: Int32 = ProcessInfo.processInfo.processIdentifier,
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> CaptureFilterPlan {
        CaptureFilterPlan.make(
            apps: screenApps(),
            windows: screenWindows(),
            exclusions: exclusions,
            ownProcessID: ownProcessID,
            ownBundleID: ownBundleID,
            browserReads: browserReads
        )
    }

    func screenApps() -> [ScreenApp] {
        applications.map {
            ScreenApp(
                processID: $0.processID,
                bundleID: $0.bundleIdentifier,
                name: $0.applicationName,
                parentProcessID: ParentProcess.of($0.processID)
            )
        }
    }

    func screenWindows() -> [ScreenWindow] {
        windows.map { window in
            ScreenWindow(
                windowID: window.windowID,
                processID: window.owningApplication?.processID ?? ScreenWindow.noOwner,
                title: window.title ?? "",
                frame: window.frame,
                isOnScreen: window.isOnScreen,
                layer: window.windowLayer
            )
        }
    }

    func filter(for display: SCDisplay, plan: CaptureFilterPlan) -> SCContentFilter {
        SCContentFilter(
            display: display,
            including: applications.filter { plan.includedProcessIDs.contains($0.processID) },
            exceptingWindows: windows.filter { plan.exceptedWindowIDs.contains($0.windowID) }
        )
    }
}

enum ParentProcess {
    static func of(_ processID: Int32) -> Int32 {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(processID, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
        return Int32(bitPattern: info.pbi_ppid)
    }
}
