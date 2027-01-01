import Darwin
import Foundation
import RecallCore
import ScreenCaptureKit

func listingUnlessGivenUp<Listing>(
    _ list: () async throws -> Listing
) async throws -> Listing {
    let listing = try await list()
    try Task.checkCancellation()
    return listing
}

extension SCShareableContent {
    static func everything() async throws -> SCShareableContent {
        try await listingUnlessGivenUp {
            try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        }
    }

    func screenApps(
        detection: BrowserDetection = .shared,
        forSound: Bool = false
    ) -> [ScreenApp] {
        applications.map {
            ScreenApp(
                processID: $0.processID,
                bundleID: $0.bundleIdentifier,
                name: $0.applicationName,
                parentProcessID: ParentProcess.of($0.processID),
                kind: forSound
                    ? detection.kind(processID: $0.processID, bundleID: $0.bundleIdentifier)
                    : detection.screenKind(
                        processID: $0.processID,
                        bundleID: $0.bundleIdentifier
                    )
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
            .marked(by: window.owningApplication?.bundleIdentifier)
        }
    }

    func windowOwners() -> [UInt32: Int32] {
        Dictionary(
            windows.map {
                ($0.windowID, $0.owningApplication?.processID ?? ScreenWindow.noOwner)
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func filter(for display: SCDisplay, plan: CaptureFilterPlan) -> SCContentFilter {
        let included = plan.streamProcessIDs
        return SCContentFilter(
            display: display,
            including: applications.filter { included.contains($0.processID) },
            exceptingWindows: windows.filter {
                plan.exceptedWindowIDs.contains($0.windowID)
                    || plan.ownWindows[$0.windowID] != nil
            }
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
