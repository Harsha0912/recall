import CoreGraphics
import Foundation
import RecallCore

final class CaptureGate: @unchecked Sendable {
    private let lock = NSLock()
    private var plan: CaptureFilterPlan?
    private var isUpdating = false
    private var resets = 0
    private var exclusions: ExclusionList
    private var listedLocalOnly: [UInt32: Set<UInt32>] = [:]
    private var localOnlyPlaces: [UInt32: CGRect] = [:]
    private var departed: [UInt32: [UInt32: Int]] = [:]
    private var everLocalOnly: Set<UInt32> = []
    private var changes = 0
    let identity = UUID()
    private let listWindows: @Sendable () -> [OnScreenWindow]
    private let ownWindows: OwnWindows
    private let now: @Sendable () -> ContinuousClock.Instant
    private var ownPlace: OwnPlace?
    private var pictured: UUID?
    private var ownPast: [(place: OwnPlace, until: ContinuousClock.Instant)] = []
    static let ownFramesInFlight: Duration = .seconds(2)

    private struct OwnPlace: Equatable {
        var frame: CGRect
        var token: UUID?
    }

    init(
        exclusions: ExclusionList,
        listWindows: @escaping @Sendable () -> [OnScreenWindow] = OnScreenWindow.all,
        ownWindows: OwnWindows = .shared,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.now = now
        self.exclusions = exclusions
        self.listWindows = listWindows
        self.ownWindows = ownWindows
    }

    func filterChanging() {
        lock.withLock {
            isUpdating = true
            changes += 1
        }
    }

    var generation: Int { lock.withLock { resets } }

    var change: Int { lock.withLock { changes } }

    func filterApplied(
        _ plan: CaptureFilterPlan,
        exclusions: ExclusionList,
        generation: Int? = nil
    ) {
        lock.withLock {
            guard generation == nil || generation == resets else { return }
            changes += 1
            let dropped = (self.plan?.localOnlyBrowserWindows ?? [:]).keys.filter {
                plan.localOnlyBrowserWindows[$0] == nil
            }
            for known in listedLocalOnly.keys {
                for window in dropped {
                    departed[known, default: [:]][window] = Self.framesInFlight
                }
            }
            if self.plan?.ownWindows.isEmpty == false, plan.ownWindows.isEmpty {
                leaveOwnPlaceLocked()
            }
            self.plan = plan
            self.exclusions = exclusions
            isUpdating = false
            everLocalOnly.formUnion(plan.localOnlyBrowserWindows.keys)
        }
    }

    func frontWindow() -> OnScreenWindow? {
        FrontWindowJudge.frontWindow(
            in: listWindows(),
            ownProcessID: ProcessInfo.processInfo.processIdentifier
        )
    }

    func reset() {
        lock.withLock {
            resets += 1
            changes += 1
            plan = nil
            isUpdating = false
            listedLocalOnly = [:]
            localOnlyPlaces = [:]
            departed = [:]
            everLocalOnly = []
            ownPlace = nil
            ownPast = []
        }
    }

    func wasClearedBeforeDrawing(_ token: UUID, at drawn: ContinuousClock.Instant) -> Bool {
        ownWindows.wasApproved(token, before: drawn)
    }

    func ownWindowPictured(_ token: UUID) {
        lock.withLock { pictured = token }
    }

    var ownWindowNeedsPicture: Bool {
        let (plan, pictured) = lock.withLock { (self.plan, self.pictured) }
        guard let windowID = plan?.ownWindows.keys.first,
            let token = ownWindows.admitted(windowID)
        else { return false }
        return token != pictured
    }

    private func leaveOwnPlaceLocked() {
        let left = ownPlace ?? OwnPlace(frame: .infinite)
        ownPast.append((left, now() + Self.ownFramesInFlight))
        ownPlace = nil
    }

    private func seeOwnWindow(at frame: CGRect, token: UUID?) {
        lock.withLock {
            if let last = ownPlace, last.frame != frame {
                let crossed = OwnPlace(frame: last.frame.union(frame), token: last.token)
                ownPast.append((crossed, now() + Self.ownFramesInFlight))
            }
            ownPlace = OwnPlace(frame: frame, token: token)
        }
    }

    private func recentOwnPlace(on displayFrame: CGRect) -> OwnPlace? {
        lock.withLock {
            let time = now()
            ownPast.removeAll { $0.until < time }
            return ownPast.last { $0.place.frame.intersects(displayFrame) }?.place
        }
    }

    enum Verdict: Equatable, Sendable {
        case allowed(FilterInEffect)
        case filterChanging
        case unjudgedWindow
    }

    struct Admitted: Equatable, Sendable {
        var filter: FilterInEffect
        var visibility: CaptureVisibility
        var windows: [OnScreenWindow]
        var bundleIDs: [Int32: String]
        var browserProcessIDs: Set<Int32> = []
        var outsidePlan: Set<Int32> = []
        var ownWindow: UUID?
    }

    enum Admission: Equatable, Sendable {
        case allowed(Admitted)
        case filterChanging
        case unjudgedWindow
    }

    func allowsFrame(onDisplayAt displayFrame: CGRect) -> Bool {
        if case .allowed = verdict(onDisplayAt: displayFrame) { return true }
        return false
    }

    static let framesInFlight = 5

    func verdict(onDisplayAt displayFrame: CGRect) -> Verdict {
        let snapshot = lock.withLock { isUpdating ? nil : plan.map { ($0, exclusions) } }
        guard let (plan, exclusions) = snapshot else { return .filterChanging }
        let judged = judge(
            listWindows(),
            plan: plan,
            exclusions: exclusions,
            onDisplayAt: displayFrame
        )
        switch judged {
        case .allowed(let admitted):
            return admitted.visibility.isLocalOnly ? .unjudgedWindow : .allowed(admitted.filter)
        case .filterChanging: return .filterChanging
        case .unjudgedWindow: return .unjudgedWindow
        }
    }

    func admission(onDisplay displayID: UInt32, at displayFrame: CGRect) -> Admission {
        let snapshot = lock.withLock {
            if listedLocalOnly[displayID] == nil {
                listedLocalOnly[displayID] = []
                for window in everLocalOnly {
                    departed[displayID, default: [:]][window] = Self.framesInFlight
                }
            }
            return isUpdating ? nil : plan.map { ($0, exclusions) }
        }
        guard let (plan, exclusions) = snapshot else { return .filterChanging }
        let windows = listWindows()
        let judged = judge(windows, plan: plan, exclusions: exclusions, onDisplayAt: displayFrame)
        guard case .allowed(var admitted) = judged else { return judged }
        let listed: Set<UInt32> =
            switch admitted.visibility {
            case .eligible: []
            case .localOnly(let windows): windows
            }
        let watched = Set(plan.localOnlyBrowserWindows.keys).union(listed)
        var places: [UInt32: CGRect] = [:]
        for window in windows where watched.contains(window.windowID) {
            places[window.windowID] = places[window.windowID] ?? window.frame
        }
        admitted.visibility = admitted.visibility.merged(
            with: carried(listed: listed, places: places, on: displayID)
        )
        return .allowed(admitted)
    }

    func ticket(
        onDisplay displayID: UInt32,
        at displayFrame: CGRect,
        requestedAt: ContinuousClock.Instant
    ) -> FillTicket? {
        let snapshot: (CaptureFilterPlan, ExclusionList, Int, Set<UInt32>)? = lock.withLock {
            guard !isUpdating, let plan else { return nil }
            let seeded = listedLocalOnly[displayID] == nil ? everLocalOnly : []
            let pending = seeded.union((departed[displayID] ?? [:]).keys)
            return (plan, exclusions, changes, pending)
        }
        guard let (plan, exclusions, change, pending) = snapshot else { return nil }
        let windows = listWindows()
        let judged = judge(windows, plan: plan, exclusions: exclusions, onDisplayAt: displayFrame)
        guard case .allowed(let admitted) = judged else { return nil }
        let front = FrontWindowJudge.frontWindow(
            in: windows,
            ownProcessID: ProcessInfo.processInfo.processIdentifier
        )
        return FillTicket(
            issuer: identity,
            change: change,
            displayID: displayID,
            filter: admitted.filter,
            windows: admitted.windows,
            front: FrontWindowStamp(front),
            visibility: pending.isEmpty
                ? admitted.visibility
                : admitted.visibility.merged(with: .localOnly(windowIDs: pending)),
            requestedAt: requestedAt,
            ownWindow: admitted.ownWindow
        )
    }

    private func judge(
        _ windows: [OnScreenWindow],
        plan: CaptureFilterPlan,
        exclusions: ExclusionList,
        onDisplayAt displayFrame: CGRect
    ) -> Admission {
        if !plan.localOnlyBrowserWindows.isEmpty {
            let listed = Set(windows.map(\.windowID))
            guard plan.localOnlyBrowserWindows.keys.allSatisfy(listed.contains) else {
                return .unjudgedWindow
            }
        }
        var judged: [OnScreenWindow] = []
        var localOnly: Set<UInt32> = []
        var ownWindow: UUID?
        let own = windows.filter { $0.processID == plan.ownProcessID }
        for windowID in plan.ownWindows.keys {
            guard let window = own.first(where: { $0.windowID == windowID }) else {
                return .filterChanging
            }
            let token = ownWindows.admitted(windowID)
            seeOwnWindow(at: window.frame, token: token)
            guard
                window.frame.intersects(displayFrame)
                    || recentOwnPlace(on: displayFrame) != nil
            else { continue }
            guard let token else { return .filterChanging }
            guard
                !own.contains(where: {
                    $0.windowID != windowID && $0.frame.intersects(window.frame)
                })
            else { return .unjudgedWindow }
            ownWindow = token
        }
        if ownWindow == nil, let recent = recentOwnPlace(on: displayFrame) {
            guard let token = recent.token else { return .filterChanging }
            ownWindow = token
        }
        for window in windows where window.frame.intersects(displayFrame) {
            if plan.ownWindows[window.windowID] != nil {
                judged.append(window)
                continue
            }
            guard plan.includedProcessIDs.contains(window.processID),
                !plan.exceptedWindowIDs.contains(window.windowID)
            else { continue }
            if window.isNormal, plan.unnamedBackgroundProcesses.contains(window.processID) {
                return .unjudgedWindow
            }
            judged.append(window)
            if plan.browserProcessIDs.contains(window.processID) {
                guard plan.clearedBrowserWindows[window.windowID] != window.title else { continue }
                guard plan.localOnlyBrowserWindows[window.windowID] == window.title else {
                    return .unjudgedWindow
                }
                localOnly.insert(window.windowID)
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
        let processes = Set(judged.map(\.processID))
        let onDisplay = windows.filter { $0.frame.intersects(displayFrame) }.map(\.processID)
        return .allowed(
            Admitted(
                filter: FilterInEffect(plan),
                visibility: localOnly.isEmpty ? .eligible : .localOnly(windowIDs: localOnly),
                windows: judged,
                bundleIDs: plan.bundleIDs.filter { processes.contains($0.key) },
                browserProcessIDs: plan.browserProcessIDs.intersection(processes),
                outsidePlan: Set(onDisplay).subtracting(plan.includedProcessIDs),
                ownWindow: ownWindow
            )
        )
    }

    private func carried(listed: Set<UInt32>, places: [UInt32: CGRect], on display: UInt32)
        -> CaptureVisibility
    {
        lock.withLock {
            let left = (listedLocalOnly[display] ?? []).subtracting(listed)
            let moved = places.keys.filter { localOnlyPlaces[$0] != places[$0] }
            let gone = localOnlyPlaces.keys.filter { places[$0] == nil }
            listedLocalOnly[display] = listed
            localOnlyPlaces = places
            let leaving = left.union(moved).union(gone)
            for known in listedLocalOnly.keys where !leaving.isEmpty {
                for window in leaving {
                    departed[known, default: [:]][window] = Self.framesInFlight
                }
            }
            let marked = Set((departed[display] ?? [:]).keys)
            departed[display] = departed[display]?.compactMapValues { $0 > 1 ? $0 - 1 : nil }
            return marked.isEmpty ? .eligible : .localOnly(windowIDs: marked)
        }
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
