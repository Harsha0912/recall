import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private final class Desk: @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [OnScreenWindow] = []
    private var time = start

    func set(_ windows: [OnScreenWindow]) { lock.withLock { self.windows = windows } }
    func get() -> [OnScreenWindow] { lock.withLock { windows } }
    func move(to instant: ContinuousClock.Instant) { lock.withLock { time = instant } }
    var now: ContinuousClock.Instant { lock.withLock { time } }
}

private let start = ContinuousClock.now
private let left = CGRect(x: 0, y: 0, width: 1_000, height: 800)
private let right = CGRect(x: 1_000, y: 0, width: 1_000, height: 800)

private func instant(_ seconds: Double) -> ContinuousClock.Instant {
    start + .milliseconds(Int((seconds * 1_000).rounded()))
}

private func window(_ id: UInt32, _ title: String, pid: Int32, x: Double) -> OnScreenWindow {
    OnScreenWindow(
        windowID: id,
        processID: pid,
        title: title,
        frame: CGRect(x: x, y: 100, width: 600, height: 500)
    )
}

private let docs = window(200, "Docs", pid: 12, x: 100)
private let notes = window(400, "Notes", pid: 10, x: 1_100)

private func flow(_ desk: Desk) async -> FrameFlow {
    var plan = CaptureFilterPlan(includedProcessIDs: [10, 12], exceptedWindowIDs: [])
    plan.browserProcessIDs = [12]
    plan.clearedBrowserWindows = [200: "Docs"]
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 2,
        exclusions: .defaults,
        ledger: FrameLedger(now: { desk.now }, write: { _ in }),
        listWindows: { desk.get() },
        now: { desk.now }
    )
    await flow.started(plan: plan, displays: [1, 2])
    return flow
}

private func fill(_ ticket: FillTicket?, display: UInt32, at seconds: Double) throws -> ScreenFrame
{
    var frame = ScreenFrame(
        pixelBuffer: try #require(PixelBuffers.make(width: 8, height: 8)),
        capturedAt: Date(timeIntervalSinceReferenceDate: seconds),
        displayID: display,
        heldAt: instant(seconds),
        origin: .snapshot
    )
    frame.fillTicket = ticket
    return frame
}

@Test func aFillTicketCountsOnlyOnItsOwnDisplayAndWithinItsLifetime() async throws {
    let desk = Desk()
    desk.set([docs, notes])
    let flow = await flow(desk)
    let ticket = try #require(flow.fillTicket(onDisplay: 1, at: left))
    #expect(ticket.requestedAt == instant(0))

    desk.move(to: instant(0.05))
    let elsewhere = flow.arrived(try fill(ticket, display: 2, at: 0.05), onDisplayAt: right)
    #expect(!elsewhere)
    #expect(flow.held.count == 0)

    desk.move(to: instant(0.2))
    let stale = flow.arrived(try fill(ticket, display: 1, at: 0.2), onDisplayAt: left)
    #expect(!stale)
    #expect(flow.held.count == 0)
    #expect(flow.ledger.snapshot.drops[.filterChanging] == 2)

    desk.move(to: instant(0.1))
    let fresh = try #require(flow.fillTicket(onDisplay: 1, at: left))
    desk.move(to: instant(0.2))
    let onTime = flow.arrived(try fill(fresh, display: 1, at: 0.2), onDisplayAt: left)
    #expect(!onTime)
    #expect(flow.held.count == 1)
}

@Test func noTicketMeansNoFillAndTheNextTickTriesAgain() throws {
    var cadence = SteadyCadence(startedAt: instant(0))
    let firstRequest = cadence.tick(at: instant(1), displayAsleep: false)
    let first = try #require(firstRequest)
    cadence.withdraw(first)
    cadence.withdraw(first)

    let secondRequest = cadence.tick(at: instant(2), displayAsleep: false)
    let second = try #require(secondRequest)
    let arrivedLate = cadence.snapshotFinished(first, at: instant(2.01), failure: nil)
    #expect(!arrivedLate)
    let arrived = cadence.snapshotFinished(second, at: instant(2.02), failure: nil)
    #expect(arrived)

    let report = cadence.report(at: instant(2.02))
    #expect(report.skipped == [.noTicket: 1])
    #expect(report.snapshots == 1)
    #expect(report.failed.isEmpty)
}

@Test func onlyAWithdrawnFillCountsAsADenialAndItIsTakenOnce() throws {
    var cadence = SteadyCadence(startedAt: instant(0))
    let request = cadence.tick(at: instant(1), displayAsleep: false)
    let token = try #require(request)
    cadence.withdraw(token + 1)
    let beforeWithdrawal = cadence.takeDenial()
    #expect(!beforeWithdrawal)

    cadence.withdraw(token)
    let taken = cadence.takeDenial()
    let takenAgain = cadence.takeDenial()
    #expect(taken)
    #expect(!takenAgain)
}

@Test func deniedFillTicketsBringARestingSurveyForwardThenBackOffToOnceAMinute() {
    var pace = SurveyPace()
    var lastSurvey = 0
    var surveys: [Int] = []
    for second in stride(from: 2, through: 600, by: 2) {
        let due = pace.due(
            resting: true,
            heldFrames: 0,
            sinceLast: .seconds(second - lastSurvey),
            ticketDenied: true
        )
        if due {
            surveys.append(second)
            lastSurvey = second
        }
    }

    #expect(Array(surveys.prefix(6)) == [2, 6, 14, 30, 62, 122])
    #expect(surveys.count == 13)
}

@Test func aGrantedTicketEndsTheBackOffAndLeavesTheUsualRule() {
    var pace = SurveyPace()
    for _ in 0..<8 {
        _ = pace.due(resting: true, heldFrames: 0, sinceLast: .seconds(60), ticketDenied: true)
    }
    let backedOff = pace.due(
        resting: true,
        heldFrames: 0,
        sinceLast: .seconds(2),
        ticketDenied: true
    )
    #expect(!backedOff)

    let granted = pace.due(
        resting: true,
        heldFrames: 0,
        sinceLast: .seconds(2),
        ticketDenied: false
    )
    #expect(!granted)
    let deniedAgain = pace.due(
        resting: true,
        heldFrames: 0,
        sinceLast: .seconds(2),
        ticketDenied: true
    )
    #expect(deniedAgain)
    let active = pace.due(
        resting: false,
        heldFrames: 0,
        sinceLast: .seconds(2),
        ticketDenied: false
    )
    #expect(active)
}
