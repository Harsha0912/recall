import Foundation
import RecallCore
import ScreenCaptureKit

extension SCShareableContent {
    static func everything() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    func capturePlan(
        exclusions: ExclusionList,
        browserURLs: [UInt32: String] = [:],
        ownProcessID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) -> CaptureFilterPlan {
        CaptureFilterPlan.make(
            apps: applications.map {
                ScreenApp(processID: $0.processID, bundleID: $0.bundleIdentifier)
            },
            windows: screenWindows(),
            exclusions: exclusions,
            ownProcessID: ownProcessID,
            browserURLs: browserURLs
        )
    }

    func screenWindows() -> [ScreenWindow] {
        windows.compactMap { window in
            guard let owner = window.owningApplication else { return nil }
            return ScreenWindow(
                windowID: window.windowID,
                processID: owner.processID,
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
