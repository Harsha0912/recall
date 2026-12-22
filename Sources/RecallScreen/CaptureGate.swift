import CoreGraphics
import Foundation
import RecallCore

final class CaptureGate: @unchecked Sendable {
    let filters = ShownFilters()
    private let lock = NSLock()
    private var plan: CaptureFilterPlan?
    private var isUpdating = false
    private var mustHideSince: ContinuousClock.Instant?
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
    private let date: @Sendable () -> Date
    private var ownPlace: OwnPlace?
    private var ownPast: [OwnMove] = []
    private var pictured: UUID?
    private var displayFrames: [UInt32: CGRect] = [:]
    private var owed: [UInt32: ContinuousClock.Instant] = [:]
    private var streamed: [UInt32: Streamed] = [:]
    static let ownFramesInFlight: Duration = .seconds(2)
    static let latestOwnFrame: Duration = .seconds(10)

    private struct Streamed {
        var current: [FilterContents]
        var last: [FilterContents] = []
        var lastUntil: ContinuousClock.Instant?

        func filters(at time: ContinuousClock.Instant) -> [FilterContents] {
            guard let lastUntil, time < lastUntil else { return current }
            return current + last.filter { !current.contains($0) }
        }
    }

    private struct Snapshot {
        var plan: CaptureFilterPlan
        var exclusions: ExclusionList
        var streams: [FilterContents]?
    }

    private struct OwnPlace {
        var frame: CGRect
        var token: UUID?
        var seen: ContinuousClock.Instant
        var seenAt: Date
    }

    private struct OwnMove {
        var from: OwnPlace
        var to: CGRect?
        var found: ContinuousClock.Instant

        func crosses(_ display: CGRect) -> Bool {
            guard let to else { return from.frame.intersects(display) }
            return WindowPath.crosses(display, from: from.frame, to: to)
        }

        func isNear(_ display: CGRect) -> Bool {
            to.map { from.frame.union($0).intersects(display) } ?? false
        }
    }

    private enum OwnTrace {
        case none, late
        case marked(UUID?, seenAt: Date)
    }

    init(
        exclusions: ExclusionList,
        listWindows: @escaping @Sendable () -> [OnScreenWindow] = OnScreenWindow.all,
        ownWindows: OwnWindows = .shared,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        date: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.now = now
        self.date = date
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

    var isClosed: Bool {
        lock.withLock { isUpdating || mustHideSince != nil || plan == nil }
    }

    var waitsToOpenByWindow: Bool {
        lock.withLock {
            guard let plan, plan.isWindowByWindow else { return false }
            return isUpdating || mustHideSince != nil
        }
    }

    func mustHide(since time: ContinuousClock.Instant, generation: Int) -> Bool {
        lock.withLock {
            guard generation == resets, plan != nil else { return false }
            changes += 1
            mustHideSince = max(mustHideSince ?? time, time)
            return true
        }
    }

    func waitsToHide(by check: ContinuousClock.Instant) -> Bool {
        lock.withLock { mustHideSince.map { $0 <= check } ?? false }
    }

    func hid(by check: ContinuousClock.Instant) {
        lock.withLock {
            guard let since = mustHideSince, since <= check else { return }
            changes += 1
            mustHideSince = nil
        }
    }

    func place(of displayID: UInt32) -> CGRect? { lock.withLock { displayFrames[displayID] } }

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

    func streamMayShow(
        _ plans: [CaptureFilterPlan],
        on displayID: UInt32,
        generation: Int? = nil
    ) {
        lock.withLock {
            guard generation == nil || generation == resets else { return }
            streamed[displayID, default: Streamed(current: [])].current = plans.map(\.contents)
        }
    }

    func streamShows(
        _ plan: CaptureFilterPlan,
        on displayID: UInt32,
        keepingLast: Bool = false,
        generation: Int? = nil
    ) {
        lock.withLock {
            guard generation == nil || generation == resets else { return }
            let time = now()
            var next = Streamed(current: [plan.contents])
            if keepingLast, let before = streamed[displayID] {
                next.last = before.filters(at: time)
                next.lastUntil = time + FrameHold<ScreenFrame>.settle
            }
            streamed[displayID] = next
        }
    }

    func leavesOutNewWindows(of processID: Int32) -> Bool {
        lock.withLock {
            guard let plan, plan.windowByWindow.contains(processID) else { return false }
            let time = now()
            return !streamed.values.contains { entry in
                entry.filters(at: time).contains { $0.apps.contains(processID) }
            }
        }
    }

    private func streamsLocked(on displayID: UInt32?) -> [FilterContents]? {
        guard let plan else { return nil }
        let time = now()
        let entries = displayID.map { id in streamed[id].map { [$0] } ?? [] }
        let found = (entries ?? Array(streamed.values)).flatMap { $0.filters(at: time) }
        guard plan.isWindowByWindow || found.contains(where: \.isWindowByWindow) else {
            return nil
        }
        return found.isEmpty ? [plan.contents] : found
    }

    private func snapshotLocked(
        on displayID: UInt32?,
        wanting wanted: CaptureFilterPlan? = nil
    ) -> Snapshot? {
        guard !isUpdating, mustHideSince == nil, let plan else { return nil }
        if let wanted {
            return Snapshot(plan: wanted, exclusions: exclusions, streams: [wanted.contents])
        }
        return Snapshot(
            plan: plan,
            exclusions: exclusions,
            streams: streamsLocked(on: displayID)
        )
    }

    func frontWindow(in filter: FilterInEffect? = nil) -> OnScreenWindow? {
        FrontWindowJudge.frontWindow(
            in: listWindows(),
            ownProcessID: ProcessInfo.processInfo.processIdentifier,
            filter: filter
        )
    }

    func reset() {
        filters.reset()
        lock.withLock {
            resets += 1
            changes += 1
            plan = nil
            isUpdating = false
            mustHideSince = nil
            listedLocalOnly = [:]
            localOnlyPlaces = [:]
            departed = [:]
            everLocalOnly = []
            ownPlace = nil
            ownPast = []
            displayFrames = [:]
            owed = [:]
            streamed = [:]
        }
    }

    func wasApprovedWhenDrawn(
        _ token: UUID,
        at drawn: ContinuousClock.Instant,
        untilNow: Bool
    ) -> Bool {
        ownWindows.wasApproved(token, at: drawn, untilNow: untilNow)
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
        let time = now()
        let left = ownPlace ?? OwnPlace(frame: .infinite, seen: time, seenAt: date())
        ownPast.append(OwnMove(from: left, found: time))
        ownPlace = nil
        for displayID in displayFrames.keys { owed[displayID] = time }
    }

    private func seeOwnWindow(at frame: CGRect, token: UUID?) {
        lock.withLock {
            let time = now()
            if let last = ownPlace, last.frame != frame {
                ownPast.append(OwnMove(from: last, to: frame, found: time))
            }
            ownPlace = OwnPlace(frame: frame, token: token, seen: time, seenAt: date())
        }
    }

    private func ownTrace(on displayFrame: CGRect) -> OwnTrace {
        lock.withLock {
            let time = now()
            ownPast.removeAll { $0.found + Self.latestOwnFrame < time }
            let recent = ownPast.last {
                time - $0.found <= Self.ownFramesInFlight && $0.crosses(displayFrame)
            }
            guard let move = recent else { return .none }
            guard time - move.from.seen <= Self.ownFramesInFlight else { return .late }
            return .marked(move.from.token, seenAt: move.from.seenAt)
        }
    }

    func mayShowOwnWindow(
        on displayID: UInt32,
        at displayFrame: CGRect,
        drawn: ContinuousClock.Instant
    ) -> Bool {
        lock.withLock {
            let near = ownPast.contains {
                drawn <= $0.found && ($0.crosses(displayFrame) || $0.isNear(displayFrame))
            }
            if near { owed[displayID] = now() }
            return near
        }
    }

    func lookForOwnWindow() {
        let (plan, displays) = lock.withLock { (self.plan, displayFrames) }
        guard let plan, !plan.ownWindows.isEmpty else { return }
        for window in listWindows()
        where window.processID == plan.ownProcessID && plan.ownWindows[window.windowID] != nil {
            let token = ownWindows.admitted(window.windowID)
            seeOwnWindow(at: window.frame, token: token)
            guard let token else { continue }
            for (displayID, frame) in displays where window.frame.intersects(frame) {
                ownWindows.saw(token, on: displayID, at: date())
            }
        }
    }

    func owesPicture(on displayID: UInt32) -> Bool {
        lock.withLock { owed[displayID] != nil }
    }

    func released(_ frames: [ScreenFrame]) {
        lock.withLock {
            for frame in frames where frame.ownWindow == nil {
                guard let since = owed[frame.displayID], frame.earliestCapture > since else {
                    continue
                }
                owed[frame.displayID] = nil
            }
        }
    }

    private func noteRefusal(on displayID: UInt32) {
        lock.withLock {
            guard
                ownPlace != nil
                    || ownPast.contains(where: { now() - $0.found <= Self.ownFramesInFlight })
            else { return }
            owed[displayID] = now()
            pictured = nil
        }
    }

    private func noteOwnWindow(in admitted: Admitted, on displayID: UInt32) {
        guard let token = admitted.ownWindow else { return }
        if let seenAt = admitted.ownWindowSeenAt {
            ownWindows.saw(token, on: displayID, at: seenAt)
        }
        lock.withLock { owed[displayID] = now() }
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
        var ownWindowSeenAt: Date?
        var sight = Sight.something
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
        guard let snapshot = lock.withLock({ snapshotLocked(on: nil) }) else {
            return .filterChanging
        }
        let judged = judge(listWindows(), by: snapshot, onDisplayAt: displayFrame)
        switch judged {
        case .allowed(let admitted):
            return admitted.visibility.isLocalOnly ? .unjudgedWindow : .allowed(admitted.filter)
        case .filterChanging: return .filterChanging
        case .unjudgedWindow: return .unjudgedWindow
        }
    }

    func admission(
        onDisplay displayID: UInt32,
        at displayFrame: CGRect,
        wanting wanted: CaptureFilterPlan? = nil
    ) -> Admission {
        let snapshot = lock.withLock {
            displayFrames[displayID] = displayFrame
            if listedLocalOnly[displayID] == nil {
                listedLocalOnly[displayID] = []
                for window in everLocalOnly {
                    departed[displayID, default: [:]][window] = Self.framesInFlight
                }
            }
            return snapshotLocked(on: displayID, wanting: wanted)
        }
        guard let snapshot else { return .filterChanging }
        let plan = snapshot.plan
        let windows = listWindows()
        let judged = judge(windows, by: snapshot, onDisplayAt: displayFrame)
        guard case .allowed(var admitted) = judged else {
            if judged == .filterChanging { noteRefusal(on: displayID) }
            return judged
        }
        noteOwnWindow(in: admitted, on: displayID)
        if admitted.ownWindow == nil {
            admitted.sight = sight(of: windows, on: displayID, at: displayFrame, wanting: wanted)
        }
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

    func allowsPicture(on displayID: UInt32) -> Bool {
        guard let frame = lock.withLock({ displayFrames[displayID] }) else { return false }
        return ticket(onDisplay: displayID, at: frame, requestedAt: now())
            .map { $0.ownWindow == nil && $0.sight == .something } ?? false
    }

    func ticket(
        onDisplay displayID: UInt32,
        at displayFrame: CGRect,
        requestedAt: ContinuousClock.Instant,
        wanting wanted: CaptureFilterPlan? = nil
    ) -> FillTicket? {
        let found: (Snapshot, Int, Set<UInt32>)? = lock.withLock {
            guard let snapshot = snapshotLocked(on: displayID, wanting: wanted) else {
                return nil
            }
            let seeded = listedLocalOnly[displayID] == nil ? everLocalOnly : []
            let pending = seeded.union((departed[displayID] ?? [:]).keys)
            return (snapshot, changes, pending)
        }
        guard let (snapshot, change, pending) = found else { return nil }
        let windows = listWindows()
        let judged = judge(windows, by: snapshot, onDisplayAt: displayFrame)
        guard case .allowed(let admitted) = judged else { return nil }
        let front = FrontWindowJudge.frontWindow(
            in: windows,
            ownProcessID: ProcessInfo.processInfo.processIdentifier,
            filter: admitted.filter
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
            ownWindow: admitted.ownWindow,
            sight: admitted.ownWindow == nil
                ? sight(of: windows, on: displayID, at: displayFrame, wanting: wanted) : .something
        )
    }

    private func sight(
        of windows: [OnScreenWindow],
        on displayID: UInt32,
        at displayFrame: CGRect,
        wanting wanted: CaptureFilterPlan?
    ) -> Sight {
        if let wanted {
            return filters.sight(with: wanted, among: windows, at: displayFrame)
        }
        return filters.sight(among: windows, on: displayID, at: displayFrame, time: now())
    }

    private func judge(
        _ windows: [OnScreenWindow],
        by snapshot: Snapshot,
        onDisplayAt displayFrame: CGRect
    ) -> Admission {
        let (plan, exclusions, streams) = (snapshot.plan, snapshot.exclusions, snapshot.streams)
        if streams != nil, windows.isEmpty { return .unjudgedWindow }
        if !plan.localOnlyBrowserWindows.isEmpty {
            let listed = Set(windows.map(\.windowID))
            guard plan.localOnlyBrowserWindows.keys.allSatisfy(listed.contains) else {
                return .unjudgedWindow
            }
        }
        var judged: [OnScreenWindow] = []
        var localOnly: Set<UInt32> = []
        var ownWindow: UUID?
        var ownWindowSeenAt: Date?
        let own = windows.filter { $0.processID == plan.ownProcessID }
        for windowID in plan.ownWindows.keys {
            guard let window = own.first(where: { $0.windowID == windowID }) else {
                return .filterChanging
            }
            let token = ownWindows.admitted(windowID)
            seeOwnWindow(at: window.frame, token: token)
            guard window.frame.intersects(displayFrame) else { continue }
            guard let token else { return .filterChanging }
            guard
                !own.contains(where: {
                    $0.windowID != windowID && $0.frame.intersects(window.frame)
                })
            else { return .unjudgedWindow }
            ownWindow = token
            ownWindowSeenAt = date()
        }
        if ownWindow == nil {
            switch ownTrace(on: displayFrame) {
            case .none: break
            case .late, .marked(nil, _): return .filterChanging
            case .marked(let token?, let seenAt):
                ownWindow = token
                ownWindowSeenAt = seenAt
            }
        }
        for window in windows where window.frame.intersects(displayFrame) {
            if plan.ownWindows[window.windowID] != nil {
                judged.append(window)
                continue
            }
            if let streams {
                let (id, owner) = (window.windowID, window.processID)
                guard streams.contains(where: { $0.shows(windowID: id, processID: owner) })
                else { continue }
                guard plan.allows(windowID: id, processID: owner) else { return .unjudgedWindow }
            } else {
                guard plan.includedProcessIDs.contains(window.processID),
                    !plan.exceptedWindowIDs.contains(window.windowID)
                else { continue }
            }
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
                filter: FilterInEffect(plan, streams: streams),
                visibility: localOnly.isEmpty ? .eligible : .localOnly(windowIDs: localOnly),
                windows: judged,
                bundleIDs: plan.bundleIDs.filter { processes.contains($0.key) },
                browserProcessIDs: plan.browserProcessIDs.intersection(processes),
                outsidePlan: Set(onDisplay).subtracting(plan.includedProcessIDs),
                ownWindow: ownWindow,
                ownWindowSeenAt: ownWindowSeenAt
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

enum WindowPath {
    static func crosses(_ display: CGRect, from start: CGRect, to end: CGRect) -> Bool {
        var first = 0.0
        var last = 1.0
        for (before, after) in [
            (display.maxX - start.minX, display.maxX - end.minX),
            (start.maxX - display.minX, end.maxX - display.minX),
            (display.maxY - start.minY, display.maxY - end.minY),
            (start.maxY - display.minY, end.maxY - display.minY),
        ] {
            let change = after - before
            if change == 0 {
                guard before > 0 else { return false }
            } else if change > 0 {
                first = max(first, -before / change)
            } else {
                last = min(last, -before / change)
            }
        }
        return first < last
    }
}

struct OnScreenWindow: Equatable, Sendable {
    var windowID: UInt32
    var processID: Int32
    var title: String
    var frame: CGRect
    var layer = 0
    var isClear = false

    var isNormal: Bool {
        (0...ScreenWindow.floatingLayer).contains(layer)
            && frame.width >= ScreenWindow.normalMinimumSide
            && frame.height >= ScreenWindow.normalMinimumSide
    }

    var mayHoldContent: Bool {
        layer >= 0 && layer != Int(CGWindowLevelForKey(.dockWindow))
            && frame.width >= ScreenWindow.normalMinimumSide
            && frame.height >= ScreenWindow.normalMinimumSide
    }

    func isSeen(on display: CGRect) -> Bool {
        let part = frame.intersection(display)
        return !part.isNull && part.width >= min(frame.width, ScreenWindow.normalMinimumSide)
            && part.height >= min(frame.height, ScreenWindow.normalMinimumSide)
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
                layer: info[kCGWindowLayer as String] as? Int ?? 0,
                isClear: info[kCGWindowAlpha as String] as? Double == 0
            )
        }
    }
}
