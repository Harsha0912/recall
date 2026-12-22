import CoreGraphics
import Foundation

struct ShownFilter: Equatable, Sendable {
    static let coveredShare = 0.9
    private static let steps = 20

    var processIDs: Set<Int32>
    var leftOutProcessIDs: Set<Int32>
    var exceptedWindowIDs: Set<UInt32>
    var ownWindowIDs: Set<UInt32>

    init(_ plan: CaptureFilterPlan) {
        processIDs = plan.streamProcessIDs
        leftOutProcessIDs = plan.leftOutProcessIDs
        exceptedWindowIDs = plan.exceptedWindowIDs
        ownWindowIDs = Set(plan.ownWindows.keys)
    }

    func shows(_ window: OnScreenWindow) -> Bool {
        ownWindowIDs.contains(window.windowID)
            || processIDs.contains(window.processID)
                && !exceptedWindowIDs.contains(window.windowID)
    }

    func hasNothingToSee(among windows: [OnScreenWindow], on display: CGRect) -> Bool {
        let here = windows.filter { !$0.isClear && $0.isSeen(on: display) }
        guard !here.contains(where: { shows($0) && $0.mayHoldContent }) else { return false }
        let leftOut = here.filter { !shows($0) && $0.isNormal }
        let isAnyUnlisted = leftOut.contains {
            !processIDs.contains($0.processID) && !leftOutProcessIDs.contains($0.processID)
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

final class ShownFilters: @unchecked Sendable {
    typealias Instant = ContinuousClock.Instant

    static let lag: Duration = .milliseconds(100)
    private static let mostPossible = 4

    private struct Shown {
        var confirmed: ShownFilter
        var possible: [ShownFilter] = []
        var before: [ShownFilter] = []
        var changedAt: Instant?
    }

    private let lock = NSLock()
    private var shown: [UInt32: Shown] = [:]

    func started(_ plan: CaptureFilterPlan, on displayIDs: [UInt32]) {
        let filter = ShownFilter(plan)
        lock.withLock {
            shown = Dictionary(
                displayIDs.map { ($0, Shown(confirmed: filter)) },
                uniquingKeysWith: { first, _ in first }
            )
        }
    }

    func changing(to plan: CaptureFilterPlan, on displayID: UInt32) {
        let filter = ShownFilter(plan)
        lock.withLock {
            guard var known = shown[displayID], !known.possible.contains(filter) else { return }
            known.possible = Array((known.possible + [filter]).suffix(Self.mostPossible))
            shown[displayID] = known
        }
    }

    func changed(to plan: CaptureFilterPlan, on displayID: UInt32, at time: Instant) {
        let filter = ShownFilter(plan)
        lock.withLock {
            let known = shown[displayID]
            shown[displayID] = Shown(
                confirmed: filter,
                before: known.map { [$0.confirmed] + $0.possible } ?? [],
                changedAt: time
            )
        }
    }

    func reset() {
        lock.withLock { shown = [:] }
    }

    func haveNothingToSee(
        among windows: [OnScreenWindow],
        on displayID: UInt32,
        at frame: CGRect,
        time: Instant
    ) -> Bool {
        guard let known = lock.withLock({ shown[displayID] }) else { return false }
        var filters = [known.confirmed] + known.possible
        if let changedAt = known.changedAt, time < changedAt + Self.lag { filters += known.before }
        return filters.contains { $0.hasNothingToSee(among: windows, on: frame) }
    }
}
