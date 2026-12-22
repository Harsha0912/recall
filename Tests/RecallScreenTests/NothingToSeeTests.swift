import CoreGraphics
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

private let display = CGRect(x: 0, y: 0, width: 1_000, height: 700)
private let secondDisplay = CGRect(x: 1_000, y: 0, width: 1_000, height: 700)
private let origin = ContinuousClock.now

private func at(_ seconds: Double) -> ContinuousClock.Instant {
    origin + .milliseconds(Int((seconds * 1_000).rounded()))
}

private final class Stage: @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [OnScreenWindow]
    private var time = origin

    init(_ windows: [OnScreenWindow]) { self.windows = windows }

    var listed: [OnScreenWindow] { lock.withLock { windows } }
    var now: ContinuousClock.Instant { lock.withLock { time } }

    func show(_ windows: [OnScreenWindow]) { lock.withLock { self.windows = windows } }
    func set(_ instant: ContinuousClock.Instant) { lock.withLock { time = instant } }
}

private func window(
    _ windowID: UInt32,
    of processID: Int32 = 10,
    at frame: CGRect = CGRect(x: 100, y: 100, width: 400, height: 300),
    layer: Int = 0
) -> OnScreenWindow {
    OnScreenWindow(
        windowID: windowID,
        processID: processID,
        title: "",
        frame: frame,
        layer: layer
    )
}

private let leftOut = window(7, at: display)

private func released(
    _ stage: Stage,
    on screen: CGRect = display,
    beforeRelease: [OnScreenWindow]? = nil
) async -> [ScreenFrame] {
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(now: { stage.now }, write: { _ in }),
        listWindows: { stage.listed },
        now: { stage.now }
    )
    let plan = CaptureFilterPlan(includedProcessIDs: [10], exceptedWindowIDs: [7])
    await flow.started(plan: plan, displays: [1])
    var frame = squareFrame(x: 10, at: 0.1)
    frame.heldAt = at(0.1)
    _ = flow.arrived(frame, onDisplayAt: screen)
    if let beforeRelease { stage.show(beforeRelease) }
    stage.set(at(2))
    return await flow.surveyed(startedAt: at(1), plan: plan, displays: [1]) { _ in true }.released
}

private let strip = window(8, at: CGRect(x: 0, y: 0, width: 1_000, height: 52))
private let dock = window(9, at: display, layer: 20)
private let menuBar = window(11, at: CGRect(x: 0, y: 0, width: 1_000, height: 37), layer: 24)
private let wallpaper = window(12, at: display, layer: -2_147_483_623)
private let elsewhere = window(13, at: secondDisplay)

@Test(arguments: [[], [strip], [dock], [menuBar], [wallpaper], [elsewhere]])
func aPictureBesideALeftOutWindowHasNothingToSee(others: [OnScreenWindow]) async {
    let frames = await released(Stage([leftOut] + others))
    #expect(frames.map(\.hasNothingToSee) == [true])
}

@Test(arguments: [0, 3, 8, 19, 25, 101])
func anythingElseOnTheDisplayIsSomethingToSee(layer: Int) async {
    let frames = await released(Stage([window(8, layer: layer), leftOut]))
    #expect(frames.map(\.hasNothingToSee) == [false])
}

@Test func withoutALeftOutWindowThereIsAlwaysSomethingToSee() async {
    #expect(await released(Stage([])).map(\.hasNothingToSee) == [false])
    #expect(
        await released(Stage([elsewhere, leftOut]), on: secondDisplay).map(\.hasNothingToSee)
            == [false]
    )
    #expect(await released(Stage([leftOut]), on: secondDisplay).map(\.hasNothingToSee) == [false])
}

@Test func anAppMissingFromTheFilterIsNotSomethingToSee() async {
    let unlisted = window(8, of: 99, at: display)
    #expect(await released(Stage([unlisted])).map(\.hasNothingToSee) == [true])
    #expect(await released(Stage([unlisted, window(9)])).map(\.hasNothingToSee) == [false])
}

@Test func whatWasOnScreenWhenThePictureArrivedDecides() async {
    let panel = window(8, layer: 101)
    #expect(
        await released(Stage([panel, leftOut]), beforeRelease: [leftOut]).map(\.hasNothingToSee)
            == [false]
    )
    #expect(
        await released(Stage([leftOut]), beforeRelease: [panel, leftOut]).map(\.hasNothingToSee)
            == [true]
    )
}

@Test func aPictureWithNothingToSeeIsNotSaved() async throws {
    let test = try VisualTestFolder()
    let recorder = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) }
    )
    var empty = squareFrame(x: 150, at: 2)
    empty.hasNothingToSee = true
    try await recorder.start()
    await recorder.handle(squareFrame(x: 0, at: 0))
    await recorder.handle(empty)
    await recorder.handle(squareFrame(x: 0, at: 4))
    await recorder.stop()

    let saved = try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.capturedAt) == [moment(0), moment(4)])
    #expect(await recorder.ledger.snapshot.drops == [.nothingToSee: 1])
}

@Test func aPictureIsAskedForOnceThereIsSomethingToSee() async throws {
    let missed = MissedPictures()
    let stage = Stage([window(8, of: 99, at: display)])
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(now: { stage.now }, write: { _ in }),
        listWindows: { stage.listed },
        now: { stage.now },
        missed: missed
    )
    let short = CaptureFilterPlan(includedProcessIDs: [10], exceptedWindowIDs: [])
    await flow.started(plan: short, displays: [1])
    var frame = squareFrame(x: 10, at: 0.1)
    frame.heldAt = at(0.1)
    _ = flow.arrived(frame, onDisplayAt: display)
    stage.set(at(2))
    let frames = await flow.surveyed(startedAt: at(1), plan: short, displays: [1]) { _ in true }
        .released
    #expect(frames.map(\.hasNothingToSee) == [true])
    frames.forEach(missed.droppedLate)

    for second in 3..<30 {
        stage.set(at(Double(second)))
        #expect(!flow.takeMissedPicture(on: 1))
    }

    let full = CaptureFilterPlan(includedProcessIDs: [10, 99], exceptedWindowIDs: [])
    _ = await flow.surveyed(startedAt: at(29), plan: full, displays: [1]) { _ in true }
    stage.set(at(35))
    #expect(flow.takeMissedPicture(on: 1))
}

@Test func anEmptyPictureCountsAsMissed() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let recorder = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) }
    )
    try await recorder.start()
    let missed = try #require(await source.settings?.missed)
    var empty = squareFrame(x: 0, at: 0)
    empty.hasNothingToSee = true
    missed.changed(on: 1, at: empty.heldAt)
    missed.released([empty])
    await recorder.handle(empty)
    #expect(missed.isDue(on: 1, at: empty.heldAt + .seconds(2)))
    await recorder.stop()
}
