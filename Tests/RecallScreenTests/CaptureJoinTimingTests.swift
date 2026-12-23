import CoreGraphics
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallScreen

private let timingStart = ContinuousClock.now

private func at(_ seconds: Double) -> ContinuousClock.Instant {
    timingStart + .milliseconds(Int((seconds * 1_000).rounded()))
}

private let pageWindow = OnScreenWindow(
    windowID: 9,
    processID: browserPlace.processID,
    title: browserPlace.title,
    frame: browserPlace.frame
)

@Test func aWindowEventStillJudgesAFillByWhenItFinished() {
    var hold = FrameHold<String>(maxItems: 10)
    hold.windowAppeared(at: at(3))
    let fill = hold.add("fill", capturedAt: at(2.05), pixelsFrom: at(1.95))
    let stream = hold.add("stream", capturedAt: at(1.9))
    #expect(!fill)
    #expect(stream)
    #expect(hold.drops[.windowAppeared] == 1)
}

@Test func aFillIsReleasedOnlyByASurveyThatStartedAfterItFinished() {
    var hold = FrameHold<String>(maxItems: 10)
    hold.add("fill", capturedAt: at(3.1), pixelsFrom: at(2.95))
    let first = hold.surveyFinished(startedAt: at(3), appliedAt: nil, tightened: false)
    let second = hold.surveyFinished(startedAt: at(4), appliedAt: nil, tightened: false)
    #expect(first.isEmpty)
    #expect(second == ["fill"])
}

@Test func aDeleteDropsAFillRequestedBeforeItThatArrivesAfter() async throws {
    let rig = try JoinRig(source: FakeFrameSource())
    try await rig.recorder.start()
    let requested = ContinuousClock.now
    await rig.recorder.discardBuffered()
    let arrived = ContinuousClock.now + .milliseconds(20)

    var fill = squareFrame(x: 0, at: 1)
    fill.origin = .snapshot
    fill.fillTicket = FillTicket(
        issuer: UUID(),
        change: 0,
        displayID: 1,
        filter: FilterInEffect(includedProcessIDs: [42], exceptedWindowIDs: []),
        windows: [],
        front: FrontWindowStamp(nil, ordinary: []),
        visibility: .eligible,
        requestedAt: requested
    )
    fill.heldAt = arrived
    await rig.recorder.handle(CheckedFrame(frame: fill))
    var stream = squareFrame(x: 120, at: 2)
    stream.heldAt = arrived
    await rig.recorder.handle(CheckedFrame(frame: stream))

    let counts = await rig.recorder.frameCounts()
    #expect(counts.seen == 2)
    #expect(counts.kept == 1)
    await rig.recorder.stop()
    #expect(try rig.savedFrames().map(\.capturedAt) == [moment(2)])
}

@Test func aFillRequestedBeforeANewlyExcludedPageSettlesNeverReachesTheRecorder() async throws {
    var readable = CaptureFilterPlan(includedProcessIDs: [42], exceptedWindowIDs: [])
    readable.browserProcessIDs = [42]
    readable.clearedBrowserWindows[9] = browserPlace.title
    var excluded = readable
    excluded.clearedBrowserWindows = [:]
    excluded.exceptedWindowIDs = [9]

    let clock = JoinClock()
    let source = FlowFrameSource(plan: readable, windows: [pageWindow], clock: clock)
    let rig = try JoinRig(source: source)
    try await rig.recorder.start()
    await source.show(x: 0, at: 0.5)
    await source.survey(startedAt: 1, to: excluded)
    #expect(await source.showFill(x: 90, requestedAt: 2.95, at: 3.05))
    await source.show(x: 180, at: 3.05)
    await source.survey(startedAt: 4, to: excluded)
    try await waitUntil { await rig.recorder.frameCounts().kept == 1 }
    await rig.recorder.stop()

    #expect(rig.ledger.snapshot.drops[.settle] == 2)
    #expect(await rig.recorder.frameCounts().seen == 1)
    #expect(try rig.savedFrames().map(\.capturedAt) == [moment(3.05)])
}

@Test func aFillWithoutATicketNeverEntersTheHold() async throws {
    var readable = CaptureFilterPlan(includedProcessIDs: [42], exceptedWindowIDs: [])
    readable.browserProcessIDs = [42]
    readable.clearedBrowserWindows[9] = browserPlace.title

    let clock = JoinClock()
    let source = FlowFrameSource(plan: readable, windows: [pageWindow], clock: clock)
    let rig = try JoinRig(source: source)
    try await rig.recorder.start()
    #expect(await source.showFill(x: 0, requestedAt: 0.9, at: 1, ticketed: false))
    #expect(await source.showFill(x: 90, requestedAt: 1.9, at: 2))
    await source.survey(startedAt: 3)
    try await waitUntil { await rig.recorder.frameCounts().kept == 1 }
    await rig.recorder.stop()

    #expect(rig.ledger.snapshot.received == 2)
    #expect(rig.ledger.snapshot.drops[.filterChanging] == 1)
    #expect(await rig.recorder.frameCounts().seen == 1)
    #expect(try rig.savedFrames().map(\.capturedAt) == [moment(1.9)])
}
