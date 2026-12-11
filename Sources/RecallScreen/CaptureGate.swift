import CoreGraphics
import Foundation
import RecallCore

final class CaptureGate: @unchecked Sendable {
    private let lock = NSLock()
    private var plan: CaptureFilterPlan?
    private var isUpdating = false
    private var resets = 0
    private var exclusions: ExclusionList
    private let listWindows: @Sendable () -> [OnScreenWindow]

    init(
        exclusions: ExclusionList,
        listWindows: @escaping @Sendable () -> [OnScreenWindow] = OnScreenWindow.all
    ) {
        self.exclusions = exclusions
        self.listWindows = listWindows
    }

    func filterChanging() {
        lock.withLock { isUpdating = true }
    }

    var generation: Int { lock.withLock { resets } }

    func filterApplied(
        _ plan: CaptureFilterPlan,
        exclusions: ExclusionList,
        generation: Int? = nil
    ) {
        lock.withLock {
            guard generation == nil || generation == resets else { return }
            self.plan = plan
            self.exclusions = exclusions
            isUpdating = false
        }
    }

    func frontWindow() -> FrontWindowStamp? {
        FrontWindowJudge.frontWindow(
            in: listWindows(),
            ownProcessID: ProcessInfo.processInfo.processIdentifier
        ).map { FrontWindowStamp(windowID: $0.windowID, title: $0.title) }
    }

    func reset() {
        lock.withLock {
            resets += 1
            plan = nil
            isUpdating = false
        }
    }

    enum Verdict: Equatable, Sendable {
        case allowed(FilterInEffect)
        case filterChanging
        case unjudgedWindow
    }

    func allowsFrame(onDisplayAt displayFrame: CGRect) -> Bool {
        if case .allowed = verdict(onDisplayAt: displayFrame) { return true }
        return false
    }

    func verdict(onDisplayAt displayFrame: CGRect) -> Verdict {
        let (plan, isUpdating, exclusions) = lock.withLock {
            (self.plan, self.isUpdating, self.exclusions)
        }
        guard let plan, !isUpdating else { return .filterChanging }
        for window in listWindows() where window.frame.intersects(displayFrame) {
            guard plan.includedProcessIDs.contains(window.processID),
                !plan.exceptedWindowIDs.contains(window.windowID)
            else { continue }
            if plan.browserProcessIDs.contains(window.processID) {
                guard plan.clearedBrowserWindows[window.windowID] == window.title else {
                    return .unjudgedWindow
                }
            } else if plan.titleCheckedProcessIDs.contains(window.processID), window.isNormal,
                plan.clearedWindows[window.windowID] != window.title
            {
                return .unjudgedWindow
            } else if exclusions.exclusionReason(
                bundleID: "",
                windowTitle: window.title,
                url: nil
            ) != nil {
                return .unjudgedWindow
            }
        }
        return .allowed(FilterInEffect(plan))
    }
}

struct OnScreenWindow: Equatable, Sendable {
    var windowID: UInt32
    var processID: Int32
    var title: String
    var frame: CGRect
    var layer = 0

    var isNormal: Bool {
        (0...ScreenWindow.floatingLayer).contains(layer)
            && frame.width >= ScreenWindow.normalMinimumSide
            && frame.height >= ScreenWindow.normalMinimumSide
    }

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
                frame: frame,
                layer: info[kCGWindowLayer as String] as? Int ?? 0
            )
        }
    }
}
