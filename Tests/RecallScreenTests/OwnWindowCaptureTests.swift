import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private let display = CGRect(x: 0, y: 0, width: 1_000, height: 800)
private let place = CGRect(x: 100, y: 100, width: 400, height: 300)
private let me: Int32 = 13

private final class Listed: @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [OnScreenWindow] = []
    func set(_ windows: [OnScreenWindow]) { lock.withLock { self.windows = windows } }
    func get() -> [OnScreenWindow] { lock.withLock { windows } }
}

private func plan(_ own: [UInt32: UUID]) -> CaptureFilterPlan {
    CaptureFilterPlan.make(
        apps: [
            ScreenApp(processID: 10, bundleID: "com.apple.Notes"),
            ScreenApp(processID: me, bundleID: OwnApp.bundleID),
        ],
        windows: [
            ScreenWindow(windowID: 1, processID: 10, title: "Notes", frame: place),
            ScreenWindow(windowID: 9, processID: me, title: "Recall Search", frame: place),
            ScreenWindow(windowID: 8, processID: me, title: "Approve", frame: place),
        ],
        exclusions: .defaults,
        ownProcessID: me,
        ownBundleID: OwnApp.bundleID,
        ownWindows: own
    )
}

private let notes = OnScreenWindow(windowID: 1, processID: 10, title: "Notes", frame: place)
private let search = OnScreenWindow(
    windowID: 9,
    processID: me,
    title: "Recall Search",
    frame: place,
    layer: 3
)

private func gate(_ listed: Listed, _ own: OwnWindows, _ plan: CaptureFilterPlan) -> CaptureGate {
    let gate = CaptureGate(
        exclusions: .defaults,
        listWindows: { listed.get() },
        ownWindows: own
    )
    gate.filterApplied(plan, exclusions: .defaults)
    return gate
}

@Test func withNoChosenWindowThePlanIsTheOneRecallAlwaysMade() {
    let before = plan([:])
    #expect(before.includedProcessIDs == [10])
    #expect(before.ownWindows.isEmpty)
    #expect(before.bundleIDs[me] == nil)
    let listed = Listed()
    listed.set([search, notes])
    #expect(gate(listed, OwnWindows(), before).allowsFrame(onDisplayAt: display))
}

@Test func onlyTheChosenWindowEntersThePlanNeverTheApp() {
    let token = UUID()
    let chosen = plan([9: token])
    #expect(chosen.includedProcessIDs == [10])
    #expect(chosen.leftOutProcessIDs == [me])
    #expect(chosen.ownWindows == [9: token])
    #expect(!FilterInEffect(chosen).hides(windowID: 9, processID: me))
    #expect(FilterInEffect(chosen).hides(windowID: 8, processID: me))
}

@Test func addingWidensRemovingTightensAndNewContentRefreshes() {
    let token = UUID()
    #expect(plan([9: token]).streamChange(from: plan([:])) == .widens)
    #expect(plan([:]).streamChange(from: plan([9: token])) == .tightens)
    #expect(plan([9: UUID()]).streamChange(from: plan([9: token])) == .refreshesEvidence)
    #expect(plan([9: token]).streamChange(from: plan([9: token])) == .none)
}

@Test func framesWaitUntilTheWindowOnScreenIsApproved() {
    let token = UUID()
    let own = OwnWindows()
    let listed = Listed()
    listed.set([search, notes])
    own.show(9, as: token)
    let gate = gate(listed, own, plan([9: token]))
    #expect(!gate.allowsFrame(onDisplayAt: display))
    own.approve(token)
    #expect(gate.allowsFrame(onDisplayAt: display))
    guard case .allowed(let admitted) = gate.admission(onDisplay: 1, at: display) else {
        Issue.record("The approved window was refused")
        return
    }
    #expect(admitted.ownWindow == token)
    #expect(admitted.bundleIDs[me] == OwnApp.bundleID)
    own.hold(token)
    #expect(!gate.allowsFrame(onDisplayAt: display))
    own.resume(token)
    #expect(gate.allowsFrame(onDisplayAt: display))
    own.show(9, as: UUID())
    #expect(!gate.allowsFrame(onDisplayAt: display))
    own.clear()
    #expect(!gate.allowsFrame(onDisplayAt: display))
}

@Test func aWindowThatJustClosedHoldsFramesBackUntilTheFilterDropsIt() {
    let token = UUID()
    let own = OwnWindows()
    let listed = Listed()
    own.show(9, as: token)
    own.approve(token)
    listed.set([notes])
    let gate = gate(listed, own, plan([9: token]))
    #expect(!gate.allowsFrame(onDisplayAt: display))
    gate.filterApplied(plan([:]), exclusions: .defaults)
    #expect(gate.allowsFrame(onDisplayAt: display))
}

@Test func framesOfOtherDisplaysCarryTheMarkWhileTheWindowCanMove() {
    let token = UUID()
    let own = OwnWindows()
    let listed = Listed()
    own.show(9, as: token)
    own.approve(token)
    listed.set([search, notes])
    let gate = gate(listed, own, plan([9: token]))
    let other = CGRect(x: 1_000, y: 0, width: 1_000, height: 800)
    guard case .allowed(let admitted) = gate.admission(onDisplay: 2, at: other) else {
        Issue.record("The other display was refused")
        return
    }
    #expect(admitted.ownWindow == token)
    #expect(admitted.windows.isEmpty)
}

@Test func anApprovalOrMenuOverTheWindowHoldsFramesBack() {
    let token = UUID()
    let own = OwnWindows()
    let listed = Listed()
    own.show(9, as: token)
    own.approve(token)
    let gate = gate(listed, own, plan([9: token]))
    let approval = OnScreenWindow(windowID: 8, processID: me, title: "Approve", frame: place)
    listed.set([approval, search, notes])
    #expect(!gate.allowsFrame(onDisplayAt: display))
    let covered = [
        ScreenWindow(windowID: 9, processID: me, title: "Recall Search", frame: place),
        ScreenWindow(windowID: 8, processID: me, title: "Approve", frame: place, layer: 101),
    ]
    #expect(own.streamed(among: covered, ownProcessID: me).isEmpty)
    #expect(own.streamed(among: [covered[0]], ownProcessID: me) == [9: token])
}

@Test func aWindowIsNotStreamedBeforeItsFirstApprovalOrAfterAStuckCheck() {
    final class Clock: @unchecked Sendable { var time = ContinuousClock.now }
    let clock = Clock()
    let own = OwnWindows(now: { clock.time })
    let window = ScreenWindow(windowID: 9, processID: me, title: "", frame: place)
    let token = UUID()
    own.show(9, as: token)
    #expect(own.streamed(among: [window], ownProcessID: me).isEmpty)
    own.approve(token)
    let next = UUID()
    own.show(9, as: next)
    #expect(own.streamed(among: [window], ownProcessID: me) == [9: next])
    clock.time += .seconds(5)
    #expect(own.streamed(among: [window], ownProcessID: me).isEmpty)
    #expect(!own.approve(token))
    own.leaveOut(next)
    #expect(own.streamed(among: [window], ownProcessID: me).isEmpty)
}

@Test func eachRecallWindowGetsItsOwnVideoAndADeletedOneIsNeverSaved() async throws {
    let own = OwnWindows()
    let token = UUID()
    var shown = squareFrame(x: 10, at: 0)
    shown.ownWindow = token
    let segment = try OpenSegment(startingWith: shown, ownWindows: own)
    #expect(try await segment.append(shown))
    #expect(segment.accepts(shown, maxDuration: 300))
    #expect(!segment.accepts(squareFrame(x: 10, at: 1), maxDuration: 300))
    var next = squareFrame(x: 10, at: 1)
    next.ownWindow = UUID()
    #expect(!segment.accepts(next, maxDuration: 300))
    await #expect(throws: CancellationError.self) { try await segment.finish(at: moment(2)) }

    own.check { $0 == token }
    let kept = try OpenSegment(startingWith: shown, ownWindows: own)
    #expect(try await kept.append(shown))
    #expect(try await kept.finish(at: moment(2)).frames.count == 1)
}

@Test func aFrameWithARecallWindowIsNeverReadAsTheAppBehindIt() async {
    let token = UUID()
    let own = OwnWindows()
    own.show(9, as: token)
    own.approve(token)
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(),
        listWindows: { [search, notes] },
        ownWindows: own
    )
    let plan = plan([9: token])
    await flow.started(plan: plan, displays: [1])
    let frame = squareFrame(x: 10, at: 0)
    #expect(!flow.arrived(frame, onDisplayAt: display))
    let released = await flow.surveyed(startedAt: .now, plan: plan, displays: [1]) { _ in true }
        .released
    #expect(released.count == 1)
    #expect(released.first?.ownWindow == token)
    #expect(released.first?.front == nil)
}
