import Foundation
import RecallCore
import ScreenCaptureKit

/// Turns ScreenCaptureKit's list of apps and windows into a
/// `CaptureFilterPlan`, and a plan into a filter for one display.
extension SCShareableContent {
    /// Every app and window, including windows on other Spaces, so a private
    /// window is already left out when it is moved onto the screen.
    static func everything() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    /// The plan for these apps and windows. Recall's own process is always
    /// left out, so its menus never end up in the video.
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

    /// Every window with an owner, as the plan sees it.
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

    /// A filter that shows only the plan's apps on `display`, minus its
    /// excepted windows.
    func filter(for display: SCDisplay, plan: CaptureFilterPlan) -> SCContentFilter {
        SCContentFilter(
            display: display,
            including: applications.filter { plan.includedProcessIDs.contains($0.processID) },
            exceptingWindows: windows.filter { plan.exceptedWindowIDs.contains($0.windowID) }
        )
    }
}
