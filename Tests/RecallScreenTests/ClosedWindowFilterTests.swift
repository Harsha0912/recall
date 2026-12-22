import CoreGraphics
import Foundation
import RecallCore
import Testing
import os

@testable import RecallScreen

private final class ShownFilter: @unchecked Sendable {
    private let lock = NSLock()
    private var filters: [UInt32: CaptureFilterPlan]
    private var updates = 0
    private var gateOpenDuringUpdate: [Bool] = []
    private var replaced: [CaptureFilterPlan?] = []
    private let failing: @Sendable (Int, UInt32) -> Bool

    init(
        _ plan: CaptureFilterPlan,
        displays: [UInt32] = [1],
        failing: @escaping @Sendable (Int, UInt32) -> Bool = { _, _ in false }
    ) {
        filters = Dictionary(uniqueKeysWithValues: displays.map { ($0, plan) })
        self.failing = failing
    }

    var count: Int { lock.withLock { updates } }
    var wasOpen: [Bool] { lock.withLock { gateOpenDuringUpdate } }
    var changes: [(open: Bool, filter: CaptureFilterPlan?)] {
        lock.withLock { zip(gateOpenDuringUpdate, replaced).map { ($0, $1) } }
    }

    subscript(display: UInt32) -> CaptureFilterPlan? { lock.withLock { filters[display] } }

    func apply(_ plan: CaptureFilterPlan, on display: UInt32, open: Bool) -> Bool {
        lock.withLock {
            updates += 1
            gateOpenDuringUpdate.append(open)
            replaced.append(filters[display])
            guard !failing(updates, display) else { return false }
            filters[display] = plan
            return true
        }
    }
}

private struct Desk {
    static let screen = CGRect(x: 0, y: 0, width: 1_000, height: 700)
    var state = FilterSync()
    let gate = CaptureGate(exclusions: .defaults, listWindows: { [] })
    let shown: ShownFilter
    let displays: [UInt32]
    var now = ContinuousClock.now

    init(_ plan: CaptureFilterPlan, shown: ShownFilter, displays: [UInt32] = [1]) {
        self.shown = shown
        self.displays = displays
        state.started(on: displays, plan: plan)
        gate.filterApplied(plan, exclusions: .defaults)
    }

    var isOpen: Bool { gate.allowsFrame(onDisplayAt: Self.screen) }

    mutating func survey(
        _ plan: CaptureFilterPlan,
        listed: [UInt32: Int32]
    ) async -> FilterSync.Outcome {
        now += .seconds(20)
        let (gate, shown) = (gate, shown)
        return await state.sync(
            to: plan,
            displays: displays,
            listed: listed,
            now: now,
            gate: gate,
            exclusions: .defaults,
            apply: {
                shown.apply(
                    plan,
                    on: $0,
                    open: gate.allowsFrame(onDisplayAt: Self.screen)
                )
            }
        )
    }
}

private func plan(
    apps: Set<Int32> = [10],
    leavingOut windows: Set<UInt32> = [],
    without leftOut: Set<Int32> = []
) -> CaptureFilterPlan {
    var plan = CaptureFilterPlan(includedProcessIDs: apps, exceptedWindowIDs: windows)
    plan.leftOutProcessIDs = leftOut
    return plan
}

private func deskHidingAPopUp(
    displays: [UInt32] = [1]
) async -> Desk {
    let shown = ShownFilter(plan(), displays: displays)
    var desk = Desk(plan(), shown: shown, displays: displays)
    let hidden = await desk.survey(plan(leavingOut: [7]), listed: [1: 10, 7: 10])
    #expect(hidden == .applied(tightened: true))
    #expect(shown.count == displays.count)
    return desk
}

@Test func aLeftOutWindowThatClosedNeedsNoFilterChange() async {
    var desk = await deskHidingAPopUp()
    let shown = desk.shown
    let closed = await desk.survey(plan(), listed: [1: 10])
    #expect(closed == .adopted)
    #expect(shown.count == 1)
    #expect(shown[1]?.exceptedWindowIDs == [7])
    #expect(desk.isOpen)
    let settled = await desk.survey(plan(), listed: [1: 10])
    #expect(settled == .unchanged)
    #expect(shown.count == 1)
}

@Test func theNextRealChangeDropsTheClosedWindow() async {
    var desk = await deskHidingAPopUp()
    let shown = desk.shown
    _ = await desk.survey(plan(), listed: [1: 10])
    let next = await desk.survey(plan(leavingOut: [8]), listed: [1: 10, 8: 10])
    #expect(next == .applied(tightened: true))
    #expect(shown.count == 2)
    #expect(shown.wasOpen == [false, false])
    #expect(shown[1]?.exceptedWindowIDs == [8])
}

@Test func aWindowThatIsStillListedChangesTheFilterWhenItIsAllowed() async {
    var desk = await deskHidingAPopUp()
    let shown = desk.shown
    let allowed = await desk.survey(plan(), listed: [1: 10, 7: 10])
    #expect(allowed == .applied(tightened: false))
    #expect(shown.count == 2)
    #expect(shown[1]?.exceptedWindowIDs == [])
}

@Test func anEmptyWindowListChangesTheFilterAsBefore() async {
    var desk = await deskHidingAPopUp()
    let shown = desk.shown
    let empty = await desk.survey(plan(), listed: [:])
    #expect(empty == .applied(tightened: false))
    #expect(shown.count == 2)
    #expect(shown[1]?.exceptedWindowIDs == [])
}

@Test func aShortListWithoutTheAppChangesTheFilterAsBefore() async {
    let wide = plan(apps: [10, 11], leavingOut: [7])
    let shown = ShownFilter(wide)
    var desk = Desk(wide, shown: shown)
    let steady = await desk.survey(wide, listed: [1: 11, 7: 10])
    #expect(steady == .unchanged)
    let short = await desk.survey(plan(apps: [11]), listed: [1: 11])
    #expect(short == .applied(tightened: false))
    #expect(shown[1]?.includedProcessIDs == [11])
    let back = await desk.survey(wide, listed: [1: 11, 7: 10])
    #expect(back == .applied(tightened: true))
    #expect(shown.wasOpen.last == false)
    #expect(shown[1] == wide)
}

@Test func aWindowWhoseAppWasNeverSeenIsNotTakenAsClosed() async {
    let first = plan(leavingOut: [7])
    let shown = ShownFilter(first)
    var desk = Desk(first, shown: shown)
    let unknown = await desk.survey(plan(), listed: [1: 10])
    #expect(unknown == .applied(tightened: false))
    #expect(shown.count == 1)
}

@Test func aClosedWindowThatComesBackIsShownWhenAllowedAndStaysHiddenWhenNot() async {
    var desk = await deskHidingAPopUp()
    let shown = desk.shown
    _ = await desk.survey(plan(), listed: [1: 10])
    let hidden = await desk.survey(plan(leavingOut: [7]), listed: [1: 10, 7: 10])
    #expect(hidden == .adopted)
    #expect(shown.count == 1)
    #expect(shown[1]?.exceptedWindowIDs == [7])
    _ = await desk.survey(plan(), listed: [1: 10])
    let allowed = await desk.survey(plan(), listed: [1: 10, 7: 10])
    #expect(allowed == .applied(tightened: false))
    #expect(shown[1]?.exceptedWindowIDs == [])
}

@Test(arguments: [true, false])
func aNumberThatAnotherAppTakesOverClosesTheGateUntilTheFilterChanged(allowed: Bool) async {
    var desk = await deskHidingAPopUp()
    let shown = desk.shown
    _ = await desk.survey(plan(), listed: [1: 10])
    let target = allowed ? plan(apps: [10, 12]) : plan(without: [12])
    let taken = await desk.survey(target, listed: [1: 10, 7: 12])
    #expect(taken == .applied(tightened: true))
    #expect(shown.wasOpen == [false, false])
    #expect(shown[1]?.exceptedWindowIDs == [])
    #expect(desk.isOpen)
}

@Test func hidingAnAppAfterItsPopUpClosedStillChangesTheFilterAtOnce() async {
    var desk = await deskHidingAPopUp()
    let shown = desk.shown
    _ = await desk.survey(plan(), listed: [1: 10])
    let hidden = await desk.survey(plan(apps: [], without: [10]), listed: [1: 10])
    #expect(hidden == .applied(tightened: true))
    #expect(shown.wasOpen.last == false)
    #expect(shown[1]?.includedProcessIDs == [])
}

@Test func aFailedChangeRecoversWhenThePopUpClosesFirst() async {
    let shown = ShownFilter(plan(), displays: [1, 2]) { update, _ in update == 1 }
    var desk = Desk(plan(), shown: shown, displays: [1, 2])
    let failed = await desk.survey(plan(leavingOut: [7]), listed: [1: 10, 7: 10])
    #expect(failed == .failed(retryIn: .milliseconds(500), tightened: true))
    #expect(!desk.isOpen)
    let recovered = await desk.survey(plan(), listed: [1: 10])
    #expect(recovered == .applied(tightened: false))
    #expect(desk.isOpen)
    #expect(desk.state.note == nil)
    #expect(shown.count == 2)
    #expect(shown[1]?.exceptedWindowIDs == [])
    #expect(shown[2]?.exceptedWindowIDs == [7])
    let again = await desk.survey(plan(leavingOut: [7]), listed: [1: 10, 7: 10])
    #expect(again == .applied(tightened: true))
    #expect(shown.count == 3)
    #expect(shown[1]?.exceptedWindowIDs == [7])
}

@Test func aFailedChangeAfterANumberChangedHandsKeepsTheGateClosed() async {
    let shown = ShownFilter(plan()) { update, _ in update == 2 }
    var desk = Desk(plan(), shown: shown)
    _ = await desk.survey(plan(leavingOut: [7]), listed: [1: 10, 7: 10])
    _ = await desk.survey(plan(), listed: [1: 10])
    let target = plan(without: [12])
    let failed = await desk.survey(target, listed: [1: 10, 7: 12])
    #expect(failed == .failed(retryIn: .milliseconds(500), tightened: true))
    #expect(!desk.isOpen)
    let retried = await desk.survey(target, listed: [1: 10, 7: 12])
    #expect(retried == .applied(tightened: true))
    #expect(shown.wasOpen == [false, false, false])
}

@Test func aFailedChangeIsSentAgainEvenIfItsWindowHasClosed() async {
    let shown = ShownFilter(plan()) { update, _ in update == 2 }
    var desk = Desk(plan(), shown: shown)
    _ = await desk.survey(plan(leavingOut: [7]), listed: [1: 10, 7: 10])
    let failed = await desk.survey(plan(), listed: [1: 10, 7: 10])
    #expect(failed == .failed(retryIn: .milliseconds(500), tightened: false))
    let again = await desk.survey(plan(), listed: [1: 10])
    #expect(again == .applied(tightened: false))
    #expect(shown.count == 3)
    #expect(shown[1]?.exceptedWindowIDs == [])
}

@Test func aWindowListedWithoutAnOwnerForAMomentDoesNotCloseTheGate() async {
    var desk = await deskHidingAPopUp()
    let shown = desk.shown
    let unowned = await desk.survey(plan(), listed: [1: 10, 7: ScreenWindow.noOwner])
    #expect(unowned == .applied(tightened: false))
    #expect(shown.wasOpen == [false, true])
}

@Test func aRestartForgetsWhichWindowsWereLeftOut() async {
    var desk = await deskHidingAPopUp()
    let shown = desk.shown
    desk.state.started(on: [1], plan: plan(leavingOut: [7]))
    let closed = await desk.survey(plan(), listed: [1: 10])
    #expect(closed == .applied(tightened: false))
    #expect(shown.count == 2)
}

@Test func aClosedWindowNeedsNoChangeDuringAVideoTrialEither() async {
    func trial(_ windows: Set<UInt32>) -> CaptureFilterPlan {
        var plan = CaptureFilterPlan.make(
            apps: [ScreenApp(processID: 10, bundleID: "test.browser", name: "Browser")],
            windows: [],
            exclusions: .defaults,
            ownProcessID: 1,
            recordingEvidence: true
        )
        plan.exceptedWindowIDs = windows
        return plan
    }
    let shown = ShownFilter(trial([])) { update, _ in update == 2 }
    var desk = Desk(trial([]), shown: shown)
    let hidden = await desk.survey(trial([7]), listed: [1: 10, 7: 10])
    #expect(hidden == .applied(tightened: true))
    let closed = await desk.survey(trial([]), listed: [1: 10])
    #expect(closed == .adopted)
    #expect(shown.count == 1)
    let failed = await desk.survey(trial([8]), listed: [1: 10, 8: 10])
    #expect(failed == .failed(retryIn: .milliseconds(500), tightened: true))
    let sent = await desk.survey(trial([]), listed: [1: 10])
    #expect(sent == .applied(tightened: true))
    #expect(shown.wasOpen == [false, false, false])
    #expect(shown[1]?.exceptedWindowIDs == [])
}

private struct Dice: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return (state >> 33) ^ (state << 31)
    }
}

@Test(arguments: 1...60)
func whateverOpensAndClosesTheFilterHidesEveryLeftOutWindow(seed: Int) async {
    var dice = Dice(state: UInt64(seed))
    let first = plan(apps: [10, 11, 12])
    let shown = ShownFilter(first, displays: [1, 2]) { update, display in
        (update * 7 + Int(display) + seed) % 9 == 0
    }
    var desk = Desk(first, shown: shown, displays: [1, 2])
    var windows: [UInt32: Int32] = [1: 10, 2: 11, 3: 12]
    var hidden: Set<UInt32> = []
    var surveys = 0
    for _ in 0..<150 {
        let window = UInt32.random(in: 1...9, using: &dice)
        switch Int.random(in: 0..<10, using: &dice) {
        case 0...3: windows[window] = windows[window] ?? Int32.random(in: 10...13, using: &dice)
        case 4...6: windows[window] = nil
        case 7: hidden.insert(window)
        default: hidden.remove(window)
        }
        var listed = windows
        if Int.random(in: 0..<12, using: &dice) == 0 { listed = listed.filter { $0.value != 10 } }
        let excluded: Set<Int32> = Int.random(in: 0..<8, using: &dice) == 0 ? [12, 13] : [13]
        let apps = Set(listed.values).union(listed == windows ? [10, 11, 12] : [11, 12])
            .subtracting(excluded)
        let target = plan(
            apps: apps,
            leavingOut: hidden.filter { listed[$0].map(apps.contains) ?? false },
            without: excluded
        )
        func protected(_ filter: CaptureFilterPlan?) -> [UInt32] {
            listed.compactMap { window, owner in
                let isException = filter?.exceptedWindowIDs.contains(window) ?? false
                let isIncluded = filter?.includedProcessIDs.contains(owner) ?? true
                let mustHide =
                    excluded.contains(owner) || target.exceptedWindowIDs.contains(window)
                return mustHide && isIncluded != isException ? window : nil
            }
        }
        let before = shown.count
        let outcome = await desk.survey(target, listed: listed)
        for change in shown.changes.dropFirst(before) where change.open {
            #expect(protected(change.filter).isEmpty, "open during a change, seed \(seed)")
        }
        if desk.isOpen {
            for display in desk.displays {
                #expect(protected(shown[display]).isEmpty, "open afterwards, seed \(seed)")
            }
        }
        switch outcome {
        case .failed, .waiting: continue
        case .unchanged, .adopted, .applied: surveys += 1
        }
        for display in desk.displays {
            guard let filter = shown[display] else {
                Issue.record("display \(display) has no filter")
                continue
            }
            #expect(filter.includedProcessIDs.isDisjoint(with: excluded))
            #expect(filter.includedProcessIDs.isSuperset(of: apps))
            for (window, owner) in listed {
                let isException = filter.exceptedWindowIDs.contains(window)
                let isVisible = filter.includedProcessIDs.contains(owner) != isException
                let mayShow = apps.contains(owner) && !target.exceptedWindowIDs.contains(window)
                #expect(isVisible == mayShow, "window \(window) of \(owner), seed \(seed)")
            }
        }
    }
    #expect(surveys > 100)
}

@Test(arguments: [true, false])
func picturesHeldWhileAPopUpClosesComeThroughWithoutAFilterChange(isListed: Bool) async {
    let start = ContinuousClock.now
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(),
        listWindows: { [] },
        now: { start + .seconds(20) }
    )
    let hiding = plan(leavingOut: [7])
    await flow.started(plan: hiding, displays: [1])
    let updates = OSAllocatedUnfairLock(initialState: 0)
    func survey(
        _ target: CaptureFilterPlan,
        listed: [UInt32: Int32],
        at time: ContinuousClock.Instant
    ) async -> FrameFlow.Surveyed {
        await flow.surveyed(startedAt: time, plan: target, displays: [1], listed: listed) { _ in
            updates.withLock { $0 += 1 }
            return true
        }
    }
    _ = await survey(hiding, listed: [1: 10, 7: 10], at: start)
    var picture = squareFrame(x: 10, at: 1)
    picture.heldAt = start + .seconds(1)
    #expect(!flow.arrived(picture, onDisplayAt: Desk.screen))
    let listed: [UInt32: Int32] = isListed ? [1: 10, 7: 10] : [1: 10]
    let result = await survey(plan(), listed: listed, at: start + .seconds(2))
    #expect(result.released.count == 1)
    #expect(result.filterChanged == isListed)
    #expect(updates.withLock { $0 } == (isListed ? 1 : 0))
}
