import CoreGraphics
import Foundation

struct ShownFilter: Equatable, Sendable {
    static let coveredShare = 0.9
    static let notificationCenter = "com.apple.notificationcenterui"
    private static let steps = 20

    var processIDs: Set<Int32>
    var leftOutProcessIDs: Set<Int32>
    var exceptedWindowIDs: Set<UInt32>
    var ownWindowIDs: Set<UInt32>
    var windowByWindow: FilterContents?
    var notificationProcessIDs: Set<Int32>

    init(_ plan: CaptureFilterPlan) {
        processIDs = plan.streamProcessIDs.union(plan.windowByWindow)
        leftOutProcessIDs = plan.leftOutProcessIDs
        exceptedWindowIDs = plan.exceptedWindowIDs
        ownWindowIDs = Set(plan.ownWindows.keys)
        windowByWindow = plan.isWindowByWindow ? plan.contents : nil
        notificationProcessIDs = Set(
            plan.bundleIDs.filter { $0.value == Self.notificationCenter }.keys
        )
    }

    func shows(_ window: OnScreenWindow) -> Bool {
        if let windowByWindow {
            return windowByWindow.shows(windowID: window.windowID, processID: window.processID)
        }
        return ownWindowIDs.contains(window.windowID)
            || processIDs.contains(window.processID)
                && !exceptedWindowIDs.contains(window.windowID)
    }

    func hasNothingToSee(
        among windows: [OnScreenWindow],
        on display: CGRect,
        excluding known: Set<Int32> = []
    ) -> Bool {
        let here = windows.filter {
            !$0.isClear && !notificationProcessIDs.contains($0.processID) && $0.isSeen(on: display)
        }
        guard !here.contains(where: { shows($0) && $0.mayHoldContent }) else { return false }
        let leftOut = here.filter { !shows($0) && $0.isNormal }
        let isAnyUnlisted = leftOut.contains {
            !processIDs.contains($0.processID) && !leftOutProcessIDs.contains($0.processID)
                && !known.contains($0.processID)
        }
        return isAnyUnlisted || Self.covers(leftOut.map(\.frame), display)
    }

    private static func covers(_ frames: [CGRect], _ display: CGRect) -> Bool {
        guard !frames.isEmpty else { return false }
        var covered = 0
        for row in 0..<steps {
            for column in 0..<steps {
                let point = CGPoint(
                    x: display.minX + display.width * (Double(column) + 0.5) / Double(steps),
                    y: display.minY + display.height * (Double(row) + 0.5) / Double(steps)
                )
                if frames.contains(where: { $0.contains(point) }) { covered += 1 }
            }
        }
        return Double(covered) >= coveredShare * Double(steps * steps)
    }
}

enum Sight: Equatable, Sendable {
    case something
    case unsure
    case nothing
}

final class ShownFilters: @unchecked Sendable {
    typealias Instant = ContinuousClock.Instant

    static let lag: Duration = .milliseconds(100)
    private static let mostFailed = 4

    private struct Shown {
        var inUse: [ShownFilter]
        var coming: ShownFilter?
        var before: [ShownFilter] = []
        var changedAt: Instant?

        func sight(at time: Instant, showsNothing: (ShownFilter) -> Bool) -> Sight {
            let isRecent = changedAt.map { time < $0 + ShownFilters.lag } ?? false
            let groups = [inUse, coming.map { [$0] } ?? [], isRecent ? before : []]
            let isAnyEmpty = groups.contains { !$0.isEmpty && $0.allSatisfy(showsNothing) }
            guard isAnyEmpty else { return .something }
            return coming != nil || isRecent ? .unsure : .nothing
        }
    }

    private let lock = NSLock()
    private var shown: [UInt32: Shown] = [:]
    private var leftOut: Set<Int32> = []

    func started(_ plan: CaptureFilterPlan, on displayIDs: [UInt32]) {
        let filter = ShownFilter(plan)
        lock.withLock {
            leftOut = plan.leftOutProcessIDs
            shown = Dictionary(
                displayIDs.map { ($0, Shown(inUse: [filter])) },
                uniquingKeysWith: { first, _ in first }
            )
        }
    }

    func learn(_ plan: CaptureFilterPlan) {
        lock.withLock { leftOut = plan.leftOutProcessIDs }
    }

    func changing(to plan: CaptureFilterPlan, on displayID: UInt32) {
        lock.withLock { shown[displayID]?.coming = ShownFilter(plan) }
    }

    func changed(to plan: CaptureFilterPlan, on displayID: UInt32, at time: Instant) {
        lock.withLock {
            shown[displayID] = Shown(
                inUse: [ShownFilter(plan)],
                before: shown[displayID]?.inUse ?? [],
                changedAt: time
            )
        }
    }

    func failedToChange(on displayID: UInt32) {
        lock.withLock {
            guard var known = shown[displayID], let failed = known.coming else { return }
            known.coming = nil
            if !known.inUse.contains(failed), known.inUse.count <= Self.mostFailed {
                known.inUse.append(failed)
            }
            shown[displayID] = known
        }
    }

    func settled(on displayIDs: [UInt32]) {
        lock.withLock {
            for displayID in displayIDs {
                guard let first = shown[displayID]?.inUse.first else { continue }
                shown[displayID]?.inUse = [first]
            }
        }
    }

    func reset() {
        lock.withLock {
            shown = [:]
            leftOut = []
        }
    }

    func sight(
        with plan: CaptureFilterPlan,
        among windows: [OnScreenWindow],
        at frame: CGRect
    ) -> Sight {
        let leftOut = lock.withLock { self.leftOut }
        let isEmpty = ShownFilter(plan).hasNothingToSee(
            among: windows,
            on: frame,
            excluding: leftOut
        )
        return isEmpty ? .nothing : .something
    }

    func sight(
        among windows: [OnScreenWindow],
        on displayID: UInt32,
        at frame: CGRect,
        time: Instant
    ) -> Sight {
        let (known, leftOut) = lock.withLock { (shown[displayID], self.leftOut) }
        guard let known else { return .something }
        return known.sight(at: time) {
            $0.hasNothingToSee(among: windows, on: frame, excluding: leftOut)
        }
    }
}
