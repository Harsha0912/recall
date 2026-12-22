import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen
@testable import RecallStorage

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
    listed.set([search, notes])
    let gate = gate(listed, own, plan([9: token]))
    #expect(gate.allowsFrame(onDisplayAt: display))
    listed.set([notes])
    #expect(!gate.allowsFrame(onDisplayAt: display))
    gate.filterApplied(plan([:]), exclusions: .defaults)
    #expect(gate.allowsFrame(onDisplayAt: display))
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now
    var time: ContinuousClock.Instant { lock.withLock { instant } }
    func pass(_ duration: Duration) { lock.withLock { instant += duration } }
}

private let other = CGRect(x: 1_000, y: 0, width: 1_000, height: 800)
private let third = CGRect(x: 0, y: 2_000, width: 1_000, height: 800)

private func mark(_ gate: CaptureGate, _ displayID: UInt32, _ frame: CGRect) -> UUID?? {
    guard case .allowed(let admitted) = gate.admission(onDisplay: displayID, at: frame) else {
        return nil
    }
    return .some(admitted.ownWindow)
}

@Test func onlyDisplaysTheWindowIsOnOrJustCrossedCarryItsMark() {
    let token = UUID()
    let own = OwnWindows()
    let listed = Listed()
    let clock = Clock()
    own.show(9, as: token)
    own.approve(token)
    listed.set([search, notes])
    let gate = CaptureGate(
        exclusions: .defaults,
        listWindows: { listed.get() },
        ownWindows: own,
        now: { clock.time }
    )
    gate.filterApplied(plan([9: token]), exclusions: .defaults)
    #expect(mark(gate, 1, display) == .some(token))
    #expect(mark(gate, 2, other) == .some(nil))

    clock.pass(.seconds(60))
    var moved = search
    moved.frame = place.offsetBy(dx: 1_000, dy: 0)
    listed.set([moved, notes])
    #expect(mark(gate, 2, other) == .some(token))
    #expect(mark(gate, 1, display) == .some(token))
    #expect(mark(gate, 3, third) == .some(nil))
    clock.pass(.seconds(3))
    #expect(mark(gate, 1, display) == .some(nil))
    #expect(mark(gate, 2, other) == .some(token))

    listed.set([notes])
    #expect(mark(gate, 1, display) == nil)
    gate.filterApplied(plan([:]), exclusions: .defaults)
    #expect(mark(gate, 1, display) == .some(nil))
    #expect(mark(gate, 2, other) == .some(token))
    clock.pass(.seconds(3))
    #expect(mark(gate, 2, other) == .some(nil))
}

@Test func otherDisplaysKeepRecordingWhileTheWindowIsBeingChecked() {
    let token = UUID()
    let own = OwnWindows()
    let listed = Listed()
    own.show(9, as: token)
    own.approve(token)
    listed.set([search, notes])
    let gate = gate(listed, own, plan([9: token]))
    own.hold(token)
    #expect(mark(gate, 1, display) == nil)
    #expect(mark(gate, 2, other) == .some(nil))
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
    clock.pass(.seconds(5))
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

    let copy = UUID()
    own.lookUpCopies { $0 == token ? [copy] : [] }
    let kept = try OpenSegment(startingWith: shown, ownWindows: own)
    #expect(try await kept.append(shown))
    let closed = try await kept.finish(at: moment(2))
    #expect(closed.frames.count == 1)
    #expect(closed.copies == [copy])
    let localOnly = try OpenSegment(startingWith: shown, localOnly: true, ownWindows: own)
    #expect(try await localOnly.append(shown))
    await #expect(throws: CancellationError.self) { try await localOnly.finish(at: moment(2)) }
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

@Test func videoOfARecallWindowIsNeverLeftWaitingWithoutItsMark() throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let keys = InMemoryKeyStore()
    let url = test.folder.appendingPathComponent("busy.db")
    let database = try RecallDatabase(databaseURL: url, keyStore: keys)
    let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
    database.database.setBusyTimeout(milliseconds: 0)
    let copy = Moment(
        timestamp: moment(0),
        appName: OwnApp.name,
        bundleID: OwnApp.bundleID,
        windowTitle: "Quick Search",
        text: "shown words",
        source: .accessibility,
        updatedAt: moment(5)
    )
    try database.moments.insert(copy)
    let saver = SegmentSaver(
        database: database,
        mediaFiles: test.context.mediaFiles,
        busyRetry: BusyRetry(attempts: 2) {}
    )
    var closed = ClosedSegment(
        displayID: 1,
        startedAt: moment(0),
        endedAt: moment(5),
        width: 64,
        height: 36,
        movie: Data("movie".utf8),
        frames: [KeptFrame(capturedAt: moment(1), offsetMilliseconds: 0)]
    )
    closed.copies = [copy.id]
    let folder = MediaFolder(dataDirectory: test.folder)
    let before = MediaSweep.files(under: folder.root)
    try writer.database.execute("BEGIN IMMEDIATE")
    var deferred = 0
    #expect(throws: StorageError.self) { try saver.save(closed) { _ in deferred += 1 } }
    #expect(deferred == 0)
    #expect(PendingMediaRows.count(in: folder) == 0)
    #expect(MediaSweep.files(under: folder.root) == before)
    try writer.database.execute("ROLLBACK")

    try saver.save(closed)
    #expect(
        try database.video.frames(from: moment(0), to: moment(9)).map(\.momentRowID)
            == [database.moments.rowID(for: copy.id)]
    )
    _ = try database.deleteRecords(from: moment(1), to: moment(2))
    let kept = MediaSweep.files(under: folder.root)
    #expect(throws: WindowCopyGone.self) { try saver.save(closed) }
    #expect(MediaSweep.files(under: folder.root) == kept)
}

@Test func anApprovedWindowAsksForOnePictureEvenWhenTheScreenIsStill() async throws {
    let token = UUID()
    let own = OwnWindows()
    own.show(9, as: token)
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(),
        listWindows: { [search, notes] },
        ownWindows: own
    )
    #expect(!flow.gate.ownWindowNeedsPicture)
    await flow.started(plan: plan([9: token]), displays: [1])
    #expect(!flow.gate.ownWindowNeedsPicture)
    #expect(flow.fillTicket(onDisplay: 1, at: display) == nil)
    own.approve(token)
    #expect(flow.gate.ownWindowNeedsPicture)
    let ticket = try #require(flow.fillTicket(onDisplay: 1, at: display))
    #expect(ticket.ownWindow == token)
    #expect(flow.fillTicket(onDisplay: 2, at: other)?.ownWindow == nil)
    #expect(!flow.arrived(squareFrame(x: 10, at: 0), onDisplayAt: display))
    #expect(!flow.gate.ownWindowNeedsPicture)
    let next = UUID()
    own.show(9, as: next)
    #expect(!flow.gate.ownWindowNeedsPicture)
    own.approve(next)
    #expect(flow.gate.ownWindowNeedsPicture)
    own.clear()
    #expect(!flow.gate.ownWindowNeedsPicture)
}

@Test func aFrameDrawnBeforeTheApprovalIsDroppedHoweverLateItArrives() async {
    let token = UUID()
    let own = OwnWindows()
    own.show(9, as: token)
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
    let before = ContinuousClock.now
    own.approve(token)
    var late = squareFrame(x: 10, at: 0)
    late.drawnAt = before
    #expect(!flow.arrived(late, onDisplayAt: display))
    #expect(flow.gate.ownWindowNeedsPicture)
    var fresh = squareFrame(x: 20, at: 1)
    fresh.drawnAt = .now
    #expect(!flow.arrived(fresh, onDisplayAt: display))
    let released = await flow.surveyed(startedAt: .now, plan: plan, displays: [1]) { _ in true }
        .released
    #expect(released.map(\.capturedAt) == [fresh.capturedAt])
}

@Test func aDroppedPictureIsAskedForAgain() async throws {
    let token = UUID()
    let own = OwnWindows()
    own.show(9, as: token)
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(),
        listWindows: { [search, notes] },
        ownWindows: own
    )
    await flow.started(plan: plan([9: token]), displays: [1])
    own.approve(token)
    _ = await flow.surveyed(startedAt: .now, plan: plan([:]), displays: [1]) { _ in true }
    _ = await flow.surveyed(startedAt: .now, plan: plan([9: token]), displays: [1]) { _ in true }
    #expect(flow.gate.ownWindowNeedsPicture)
    #expect(!flow.arrived(squareFrame(x: 10, at: 0), onDisplayAt: display))
    #expect(flow.gate.ownWindowNeedsPicture)
}
