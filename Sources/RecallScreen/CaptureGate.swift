import CoreGraphics
import Foundation
import RecallCore

/// Decides, at the moment each frame is captured, whether the capture
/// filter still matches the screen. If not, the frame is dropped.
///
/// The filter is rebuilt every two seconds. In between, a browser tab can
/// switch to a blocked site, or a new window can open. Most of those change
/// what the window server knows: a new window, or a new window title (the
/// title follows the tab). So for every frame the gate lists the windows on
/// that display, which takes about a millisecond, and drops the frame when
///
/// - a browser window is new, or its title changed since its address was
///   checked;
/// - a window of another app now has a private window title;
/// - a new filter is being applied right now.
///
/// What it cannot see: a page that changes to a blocked site and keeps the
/// same title. That stays until the next refresh, at most two seconds.
final class CaptureGate: @unchecked Sendable {
    private let lock = NSLock()
    private var plan: CaptureFilterPlan?
    private var isUpdating = false
    private var exclusions: ExclusionList
    private let listWindows: @Sendable () -> [OnScreenWindow]

    init(
        exclusions: ExclusionList,
        listWindows: @escaping @Sendable () -> [OnScreenWindow] = OnScreenWindow.all
    ) {
        self.exclusions = exclusions
        self.listWindows = listWindows
    }

    /// A new filter is about to be applied. Frames are held back until
    /// `filterApplied` says it is in place.
    func filterChanging() {
        lock.withLock { isUpdating = true }
    }

    /// `plan` is what the streams show from now on.
    func filterApplied(_ plan: CaptureFilterPlan, exclusions: ExclusionList) {
        lock.withLock {
            self.plan = plan
            self.exclusions = exclusions
            isUpdating = false
        }
    }

    /// Forgets the plan, so every frame is dropped until the next one.
    func reset() {
        lock.withLock {
            plan = nil
            isUpdating = false
        }
    }

    /// True when a frame of the display at `displayFrame` may be kept.
    func allowsFrame(onDisplayAt displayFrame: CGRect) -> Bool {
        let (plan, isUpdating, exclusions) = lock.withLock {
            (self.plan, self.isUpdating, self.exclusions)
        }
        guard let plan, !isUpdating else { return false }
        for window in listWindows() where window.frame.intersects(displayFrame) {
            guard plan.includedProcessIDs.contains(window.processID),
                !plan.exceptedWindowIDs.contains(window.windowID)
            else { continue }
            if plan.browserProcessIDs.contains(window.processID) {
                guard plan.clearedBrowserWindows[window.windowID] == window.title else {
                    return false
                }
            } else if exclusions.exclusionReason(
                bundleID: "",
                windowTitle: window.title,
                url: nil
            ) != nil {
                return false
            }
        }
        return true
    }
}

/// A window the window server says is on screen right now.
struct OnScreenWindow: Equatable, Sendable {
    var windowID: UInt32
    var processID: Int32
    var title: String
    var frame: CGRect

    /// Every on-screen window, front to back. Titles need the Screen
    /// Recording permission, which the visual record has.
    @Sendable static func all() -> [OnScreenWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return list.compactMap { info in
            guard let number = info[kCGWindowNumber as String] as? UInt32,
                let owner = info[kCGWindowOwnerPID as String] as? Int32,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return OnScreenWindow(
                windowID: number,
                processID: owner,
                title: info[kCGWindowName as String] as? String ?? "",
                frame: frame
            )
        }
    }
}
