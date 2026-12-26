import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private final class Scene: @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [OnScreenWindow] = []
    private var time = origin

    func set(_ windows: [OnScreenWindow]) { lock.withLock { self.windows = windows } }
    func get() -> [OnScreenWindow] { lock.withLock { windows } }
    func move(to instant: ContinuousClock.Instant) { lock.withLock { time = instant } }
    var now: ContinuousClock.Instant { lock.withLock { time } }
}

private let origin = ContinuousClock.now
private let left = CGRect(x: 0, y: 0, width: 1_000, height: 800)
private let right = CGRect(x: 1_000, y: 0, width: 1_000, height: 800)

private func at(_ seconds: Double) -> ContinuousClock.Instant {
    origin + .milliseconds(Int((seconds * 1_000).rounded()))
}

private func shown(_ id: UInt32, _ title: String, pid: Int32 = 12, x: Double = 100)
    -> OnScreenWindow
{
    OnScreenWindow(
        windowID: id,
        processID: pid,
        title: title,
        frame: CGRect(x: x, y: 100, width: 600, height: 500)
    )
}

private let docs = shown(200, "Docs")
private let board = shown(201, "Board")
private let notes = shown(400, "Notes", pid: 10, x: 1_100)

private func plan(localOnly: [UInt32: String] = [:]) -> CaptureFilterPlan {
    var plan = CaptureFilterPlan(includedProcessIDs: [10, 12], exceptedWindowIDs: [300])
    plan.browserProcessIDs = [12]
    plan.clearedBrowserWindows = [200: "Docs"]
    plan.localOnlyBrowserWindows = localOnly
    return plan
}

private func makeFlow(_ scene: Scene) -> FrameFlow {
    FrameFlow(
        maxFramesPerSecond: 1,
        displays: 2,
        exclusions: .defaults,
        ledger: FrameLedger(now: { scene.now }, write: { _ in }),
        listWindows: { scene.get() },
        now: { scene.now }
    )
}

private func frame(_ ticket: FillTicket?, display: UInt32 = 1, at seconds: Double) throws
    -> ScreenFrame
{
    var frame = ScreenFrame(
        pixelBuffer: try #require(PixelBuffers.make(width: 8, height: 8)),
        capturedAt: Date(timeIntervalSinceReferenceDate: seconds),
        displayID: display,
        heldAt: at(seconds)
    )
    frame.fillTicket = ticket
    return frame
}

private func drops(_ flow: FrameFlow) -> [FrameDrop: Int] { flow.ledger.snapshot.drops }

@Test func aTicketIsIssuedOnlyWhileTheGateCouldAdmitAFrameOnThatDisplay() async {
    let scene = Scene()
    scene.set([docs])
    let flow = makeFlow(scene)
    #expect(flow.fillTicket(onDisplay: 1, at: left) == nil)
    await flow.started(plan: plan(), displays: [1])
    #expect(flow.fillTicket(onDisplay: 1, at: left)?.visibility == .eligible)
    flow.gate.filterChanging()
    #expect(flow.fillTicket(onDisplay: 1, at: left) == nil)
    flow.gate.filterApplied(plan(), exclusions: .defaults)
    scene.set([docs, shown(202, "Unknown")])
    #expect(flow.fillTicket(onDisplay: 1, at: left) == nil)

    let trial = makeFlow(scene)
    await trial.started(plan: plan(localOnly: [201: "Board"]), displays: [1])
    scene.set([])
    #expect(trial.fillTicket(onDisplay: 1, at: left) == nil)
    scene.set([docs])
    #expect(trial.fillTicket(onDisplay: 1, at: left) == nil)
    scene.set([docs, board])
    #expect(trial.fillTicket(onDisplay: 1, at: left)?.visibility == .localOnly(windowIDs: [201]))
}

@Test func aFillWhoseDisplayIsUnchangedSinceItsTicketIsHeldLikeAStreamFrame() async throws {
    let scene = Scene()
    scene.set([docs, notes])
    let flow = makeFlow(scene)
    await flow.started(plan: plan(), displays: [1])
    let ticket = flow.fillTicket(onDisplay: 1, at: left)
    #expect(ticket?.requestedAt == at(0))
    scene.move(to: at(0.1))
    let fill1 = try frame(ticket, at: 0.1)
    #expect(!flow.arrived(fill1, onDisplayAt: left))
    let fill2 = try frame(nil, at: 0.1)
    #expect(!flow.arrived(fill2, onDisplayAt: left))
    #expect(flow.held.count == 2)
    #expect(drops(flow).values.reduce(0, +) == 0)
}

@Test func aFillIsDroppedWhenTheGateChangedAfterItsTicketEvenIfItChangedBack() async throws {
    let scene = Scene()
    scene.set([docs])
    let flow = makeFlow(scene)
    await flow.started(plan: plan(), displays: [1])
    let ticket = flow.fillTicket(onDisplay: 1, at: left)
    flow.gate.filterChanging()
    flow.gate.filterApplied(plan(), exclusions: .defaults)
    let fill3 = try frame(ticket, at: 0)
    #expect(!flow.arrived(fill3, onDisplayAt: left))

    let restarted = flow.fillTicket(onDisplay: 1, at: left)
    await flow.stopped()
    await flow.started(plan: plan(), displays: [1])
    let fill4 = try frame(restarted, at: 0)
    #expect(!flow.arrived(fill4, onDisplayAt: left))

    let other = makeFlow(scene)
    await other.started(plan: plan(), displays: [1])
    let fill5 = try frame(flow.fillTicket(onDisplay: 1, at: left), at: 0)
    #expect(!other.arrived(fill5, onDisplayAt: left))

    #expect(drops(flow)[.filterChanging] == 2)
    #expect(drops(other)[.filterChanging] == 1)
    #expect(flow.held.count == 0)
    #expect(other.held.count == 0)
    let fill6 = try frame(flow.fillTicket(onDisplay: 1, at: left), at: 0)
    #expect(!flow.arrived(fill6, onDisplayAt: left))
    #expect(flow.held.count == 1)
}

@Test func aFillIsDroppedWhenItsWindowsTheFrontWindowOrItsDisplayChangedAfterItsTicket()
    async throws
{
    let scene = Scene()
    scene.set([docs, notes])
    let flow = makeFlow(scene)
    await flow.started(plan: plan(), displays: [1, 2])

    let moved = flow.fillTicket(onDisplay: 1, at: left)
    scene.set([shown(200, "Docs", x: 150), notes])
    let fill7 = try frame(moved, at: 0)
    #expect(flow.arrived(fill7, onDisplayAt: left))
    #expect(drops(flow)[.unjudgedWindow] == 1)

    scene.set([docs, notes])
    let raised = flow.fillTicket(onDisplay: 1, at: left)
    scene.set([notes, docs])
    let fill8 = try frame(raised, at: 0)
    #expect(!flow.arrived(fill8, onDisplayAt: left))
    #expect(drops(flow)[.frontChanged] == 1)

    let otherDisplay = flow.fillTicket(onDisplay: 2, at: right)
    let fill9 = try frame(otherDisplay, display: 1, at: 0)
    #expect(!flow.arrived(fill9, onDisplayAt: left))
    #expect(drops(flow)[.filterChanging] == 1)
    #expect(flow.held.count == 0)

    let fill10 = try frame(otherDisplay, display: 2, at: 0)
    #expect(!flow.arrived(fill10, onDisplayAt: right))
    #expect(flow.held.count == 1)
}

@Test func aFillStaysWhenOnlyASpinnerMovedInAnOrdinaryApp() async throws {
    let scene = Scene()
    let flow = makeFlow(scene)
    await flow.started(plan: plan(), displays: [1])

    scene.set([shown(400, "⠋ codex", pid: 10)])
    let spinning = flow.fillTicket(onDisplay: 1, at: left)
    scene.set([shown(400, "⠙ codex", pid: 10)])
    let kept = try frame(spinning, at: 0)
    #expect(!flow.arrived(kept, onDisplayAt: left))
    #expect(flow.held.count == 1)

    scene.set([shown(400, "⠙ payroll", pid: 10)])
    let renamed = try frame(spinning, at: 0)
    #expect(flow.arrived(renamed, onDisplayAt: left))
    scene.set([shown(400, "⠙ codex", pid: 10, x: 150)])
    let moved = try frame(spinning, at: 0)
    #expect(flow.arrived(moved, onDisplayAt: left))
    scene.set([shown(401, "⠙ codex", pid: 10)])
    let other = try frame(spinning, at: 0)
    #expect(flow.arrived(other, onDisplayAt: left))
    #expect(drops(flow)[.unjudgedWindow] == 3)
    #expect(flow.held.count == 1)
}

@Test func aFillThatArrivesAfterItsTicketsLifetimeIsDropped() async throws {
    let scene = Scene()
    scene.set([docs])
    let flow = makeFlow(scene)
    await flow.started(plan: plan(), displays: [1])
    let ticket = flow.fillTicket(onDisplay: 1, at: left)
    scene.move(to: at(0.15))
    let fill11 = try frame(ticket, at: 0.15)
    #expect(!flow.arrived(fill11, onDisplayAt: left))
    #expect(flow.held.count == 1)
    scene.move(to: at(0.151))
    let fill12 = try frame(ticket, at: 0.151)
    #expect(!flow.arrived(fill12, onDisplayAt: left))
    #expect(flow.held.count == 1)
    #expect(drops(flow)[.filterChanging] == 1)
}

@Test func marksPendingWhenAFillWasRequestedStayOnItAfterStreamFramesUseThemUp() async throws {
    let scene = Scene()
    scene.set([docs, board])
    let trial = plan(localOnly: [201: "Board"])
    var cleared = plan()
    cleared.clearedBrowserWindows[201] = "Board"
    let flow = makeFlow(scene)
    await flow.started(plan: trial, displays: [1])
    _ = flow.arrived(try frame(nil, at: 0), onDisplayAt: left)
    flow.gate.filterApplied(cleared, exclusions: .defaults)
    let ticket = flow.fillTicket(onDisplay: 1, at: left)
    #expect(ticket?.visibility == .localOnly(windowIDs: [201]))
    for _ in 0..<CaptureGate.framesInFlight {
        _ = flow.arrived(try frame(nil, at: 0), onDisplayAt: left)
    }
    _ = flow.arrived(try frame(ticket, at: 0), onDisplayAt: left)
    _ = flow.arrived(try frame(nil, at: 0), onDisplayAt: left)

    let result = await flow.surveyed(startedAt: at(1), plan: cleared, displays: [1]) { _ in true }
    let local = CaptureVisibility.localOnly(windowIDs: [201])
    #expect(
        result.released.map(\.visibility)
            == Array(repeating: local, count: CaptureGate.framesInFlight + 2) + [.eligible]
    )
}

@Test func aHoldCutoffDropsAFillRequestedBeforeItEvenWhenTheFillArrivesAfter() {
    var hold = FrameHold<String>(maxItems: 10)
    hold.add("held fill", capturedAt: at(1.05), pixelsFrom: at(0.95))
    hold.add("held stream frame", capturedAt: at(1.05))
    _ = hold.surveyFinished(startedAt: at(0), appliedAt: at(-1), tightened: true)
    #expect(hold.heldTimes == [at(1.05)])
    hold.add("late fill", capturedAt: at(1.1), pixelsFrom: at(0.99))
    hold.add("late stream frame", capturedAt: at(1.1))
    #expect(hold.heldTimes == [at(1.05), at(1.1)])
    #expect(hold.drops[.settle] == 2)
}
