import CoreGraphics
import CoreVideo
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
    empty.sight = .nothing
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
    empty.sight = .nothing
    missed.changed(on: 1, at: empty.heldAt)
    missed.released([empty])
    await recorder.handle(empty)
    #expect(missed.isDue(on: 1, at: empty.heldAt + .seconds(2)))
    await recorder.stop()
}

private func plan(
    listing processIDs: Set<Int32> = [10],
    excluding leftOut: Set<Int32> = [],
    without windowIDs: Set<UInt32> = []
) -> CaptureFilterPlan {
    var plan = CaptureFilterPlan(includedProcessIDs: processIDs, exceptedWindowIDs: windowIDs)
    plan.leftOutProcessIDs = leftOut
    return plan
}

private func seesNothing(
    _ windows: [OnScreenWindow],
    through plan: CaptureFilterPlan,
    on screen: CGRect = display
) -> Bool {
    ShownFilter(plan).hasNothingToSee(among: windows, on: screen)
}

@Test func aSmallLeftOutWindowLeavesTheDesktopToSee() {
    let vault = plan(excluding: [20])
    #expect(!seesNothing([window(8, of: 20)], through: vault))
    #expect(seesNothing([window(8, of: 20, at: display)], through: vault))
    let belowTheMenuBar = CGRect(x: 0, y: 37, width: 1_000, height: 663)
    #expect(seesNothing([window(8, of: 20, at: belowTheMenuBar)], through: vault))
}

@Test func leftOutWindowsSideBySideCoverTheDisplayTogether() {
    let left = window(1, of: 20, at: CGRect(x: 0, y: 0, width: 495, height: 700))
    let right = CGRect(x: 505, y: 0, width: 495, height: 700)
    let vaults = plan(excluding: [20])
    #expect(seesNothing([left, window(2, of: 20, at: right)], through: vaults))
    #expect(!seesNothing([left], through: vaults))
    #expect(!seesNothing([left, window(2, at: right)], through: vaults))
}

@Test func aClearWindowNeitherHidesNorShowsAnything() {
    var clear = window(8, of: 20, at: display)
    clear.isClear = true
    #expect(!seesNothing([clear], through: plan(excluding: [20])))
    let blocked = window(7, of: 30, at: display)
    #expect(seesNothing([clear, blocked], through: plan(listing: [20], excluding: [30])))
}

@Test func aWindowThatOnlyTouchesTheDisplayDoesNotCount() {
    let touching = window(8, at: CGRect(x: 990, y: 0, width: 800, height: 700))
    let blocked = window(7, of: 20, at: secondDisplay)
    let vault = plan(excluding: [20])
    #expect(!seesNothing([touching, blocked], through: vault, on: secondDisplay))
    let barely = window(8, at: CGRect(x: 210, y: 0, width: 800, height: 700))
    #expect(seesNothing([barely, blocked], through: vault, on: secondDisplay))
}

private func sight(_ flow: FrameFlow) -> Sight? {
    guard case .allowed(let admitted) = flow.gate.admission(onDisplay: 1, at: display) else {
        return nil
    }
    return admitted.sight
}

private func flow(on stage: Stage) -> FrameFlow {
    FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(now: { stage.now }, write: { _ in }),
        listWindows: { stage.listed },
        now: { stage.now }
    )
}

@Test func aShortAppListThatNeverReachesTheFilterDropsNothing() async {
    let stage = Stage([window(8, of: 99, at: display)])
    let flow = flow(on: stage)
    await flow.started(plan: plan(listing: [10, 99]), displays: [1])

    stage.set(at(2))
    let result = await flow.surveyed(startedAt: at(1), plan: plan(), displays: [1]) { _ in
        Issue.record("the filter was changed")
        return true
    }

    #expect(!result.filterChanged)
    #expect(sight(flow) == .something)
}

@Test func aWiderFilterCountsOnlyOnceMacOSUsesIt() async {
    let stage = Stage([window(8, of: 99, at: display)])
    let flow = flow(on: stage)
    await flow.started(plan: plan(), displays: [1])
    #expect(sight(flow) == .nothing)

    stage.set(at(2))
    _ = await flow.surveyed(startedAt: at(1), plan: plan(listing: [10, 99]), displays: [1]) { _ in
        #expect(sight(flow) == .unsure)
        return true
    }
    #expect(sight(flow) == .unsure)
    stage.set(at(2.2))
    #expect(sight(flow) == .something)
}

@Test func aWiderFilterThatFailedMayStillBeInUse() async {
    let stage = Stage([window(8, of: 99, at: display)])
    let flow = flow(on: stage)
    await flow.started(plan: plan(), displays: [1])

    stage.set(at(2))
    _ = await flow.surveyed(startedAt: at(1), plan: plan(listing: [10, 99]), displays: [1]) { _ in
        false
    }

    #expect(sight(flow) == .something)
}

@Test func aClosedLeftOutWindowIsJudgedByTheFilterStillInUse() async {
    let stage = Stage([leftOut])
    let flow = flow(on: stage)
    await flow.started(plan: plan(without: [7]), displays: [1])
    let first = await flow.surveyed(
        startedAt: at(0),
        plan: plan(without: [7]),
        displays: [1],
        listed: [7: 10, 8: 10]
    ) { _ in true }
    #expect(!first.filterChanged)
    #expect(sight(flow) == .nothing)

    stage.show([window(8)])
    stage.set(at(2))
    let closed = await flow.surveyed(
        startedAt: at(1),
        plan: plan(),
        displays: [1],
        listed: [8: 10]
    ) { _ in
        Issue.record("the filter was changed for a window that closed")
        return true
    }
    #expect(!closed.filterChanged)
    #expect(sight(flow) == .something)

    stage.show([leftOut])
    #expect(sight(flow) == .nothing)
    stage.set(at(4))
    let back = await flow.surveyed(
        startedAt: at(3),
        plan: plan(),
        displays: [1],
        listed: [7: 10, 8: 10]
    ) { _ in
        #expect(sight(flow) == .unsure)
        return true
    }
    #expect(back.filterChanged)
    stage.set(at(4.2))
    #expect(sight(flow) == .something)
}

@Test(arguments: [true, false])
func aLeftOutPageInFullScreenIsNeverSaved(fillsTheScreen: Bool) async throws {
    let frame = fillsTheScreen ? joinDisplay : CGRect(x: 20, y: 20, width: 200, height: 120)
    let source = FlowFrameSource(
        plan: plan(listing: [42], without: [9]),
        windows: [window(9, of: 42, at: frame)]
    )
    let rig = try JoinRig(source: source)
    try await rig.recorder.start()
    for second in 0..<3 { await source.show(x: second * 90, at: Double(second)) }
    await source.survey(startedAt: 5)
    try await waitUntil { await rig.recorder.frameCounts().seen == 3 }
    await rig.recorder.stop()

    #expect(try rig.savedFrames().count == (fillsTheScreen ? 0 : 3))
    #expect(rig.ledger.snapshot.drops[.nothingToSee] == (fillsTheScreen ? 3 : nil))
}

@Test func aFilterThatFailedAndWasGivenUpIsForgotten() async {
    let page = window(7, at: display)
    let stage = Stage([page])
    let flow = flow(on: stage)
    await flow.started(plan: plan(), displays: [1])

    stage.set(at(2))
    _ = await flow.surveyed(startedAt: at(1), plan: plan(without: [7]), displays: [1]) { _ in
        false
    }
    stage.set(at(4))
    _ = await flow.surveyed(startedAt: at(3), plan: plan(), displays: [1]) { _ in
        Issue.record("the filter was changed")
        return true
    }

    #expect(sight(flow) == .something)
}

@Test func failingUpdatesKeepWhatTheFilterInUseShows() async {
    let stage = Stage([window(8, of: 99, at: display)])
    let flow = flow(on: stage)
    await flow.started(plan: plan(listing: [10, 99]), displays: [1])

    for (second, listed) in [Set<Int32>([10, 50]), [10, 50, 99], [10, 50, 99]].enumerated() {
        let time = Double(second) * 20 + 2
        stage.set(at(time))
        _ = await flow.surveyed(
            startedAt: at(time - 1),
            plan: plan(listing: listed),
            displays: [1]
        ) { _ in false }
        #expect(sight(flow) == .something)
    }
}

@Test func aBlockedAppOpenedLaterIsNotUnknown() async {
    let stage = Stage([window(8, of: 30)])
    let flow = flow(on: stage)
    await flow.started(plan: plan(), displays: [1])
    #expect(sight(flow) == .nothing)

    stage.set(at(2))
    _ = await flow.surveyed(startedAt: at(1), plan: plan(excluding: [30]), displays: [1]) { _ in
        true
    }

    #expect(sight(flow) == .something)
}

@Test func eachDisplayKeepsItsOwnFilter() async {
    let stage = Stage([
        window(8, of: 99, at: display), window(9, of: 99, at: secondDisplay),
    ])
    let flow = flow(on: stage)
    await flow.started(plan: plan(), displays: [1, 2])

    stage.set(at(2))
    _ = await flow.surveyed(startedAt: at(1), plan: plan(listing: [10, 99]), displays: [1, 2]) {
        $0 == 1
    }
    stage.set(at(3))

    let filters = flow.gate.filters
    let windows = stage.listed
    #expect(filters.sight(among: windows, on: 1, at: display, time: at(3)) == .something)
    let narrow = plan(listing: [10, 50])
    filters.changing(to: narrow, on: 2)
    #expect(filters.sight(among: windows, on: 2, at: secondDisplay, time: at(3)) == .unsure)
    #expect(filters.sight(among: windows, on: 1, at: display, time: at(3)) == .something)
}

@Test func aNotificationDoesNotMakeALeftOutPageSomethingToSee() {
    var both = plan(listing: [10, 60], excluding: [20])
    both.bundleIDs = [10: "com.example.notes", 60: "com.apple.notificationcenterui"]
    let banner = window(5, of: 60, at: display, layer: 21)
    let blocked = window(7, of: 20, at: display)
    #expect(seesNothing([banner, blocked], through: both))
    #expect(!seesNothing([banner], through: both))
    #expect(!seesNothing([banner, blocked, window(8)], through: both))
    #expect(!seesNothing([window(5, at: display, layer: 21), blocked], through: both))
}

private func darkFrame(at seconds: Double) -> ScreenFrame {
    var frame = squareFrame(x: 0, at: seconds)
    if let black = PixelBuffers.make(
        width: 320,
        height: 192,
        draw: {
            $0.setFillColor(gray: 0, alpha: 1)
            $0.fill(CGRect(x: 0, y: 0, width: 320, height: 192))
        }
    ) {
        frame.pixelBuffer = black
    }
    return frame
}

@Test(arguments: [false, true])
func slowUpdatesForNewAppsLoseOnlyBlackPictures(isBlack: Bool) async throws {
    let stage = Stage([window(8, of: 99, at: display)])
    let flow = FrameFlow(
        maxFramesPerSecond: 2,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(now: { stage.now }, write: { _ in }),
        listWindows: { stage.listed },
        now: { stage.now }
    )
    let show: @Sendable (ClosedRange<Int>) -> Void = { seconds in
        for second in seconds {
            stage.set(at(Double(second)))
            var frame =
                isBlack
                ? darkFrame(at: Double(second))
                : squareFrame(x: second % 3 * 90, at: Double(second))
            frame.heldAt = at(Double(second))
            _ = flow.arrived(frame, onDisplayAt: display)
        }
        stage.set(at(Double(seconds.upperBound + 1)))
    }
    await flow.started(plan: plan(), displays: [1])

    stage.set(at(1))
    var frames = await flow.surveyed(
        startedAt: at(1),
        plan: plan(listing: [10, 99]),
        displays: [1]
    ) { _ in
        show(2...6)
        return true
    }.released
    stage.show([window(9, of: 98, at: display)])
    frames += await flow.surveyed(
        startedAt: at(7),
        plan: plan(listing: [10, 98, 99]),
        displays: [1]
    ) { _ in
        show(8...19)
        return true
    }.released
    frames += await flow.surveyed(
        startedAt: at(21),
        plan: plan(listing: [10, 98, 99]),
        displays: [1]
    ) { _ in true }.released
    #expect(frames.count == 17)

    let test = try VisualTestFolder()
    let recorder = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) }
    )
    try await recorder.start()
    for frame in frames { await recorder.handle(frame) }
    await recorder.stop()

    let saved = try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(saved.count == (isBlack ? 0 : 17))
    #expect(await recorder.ledger.snapshot.drops[.nothingToSee] == (isBlack ? 17 : nil))
}

@Test func aBlackPictureStaysWhenTheFilterShowsSomething() async {
    var dark = darkFrame(at: 0)
    #expect(!dark.hasNothingToSee)
    dark.sight = .unsure
    #expect(dark.hasNothingToSee)
}

@Test func oneLighterPixelMakesAPictureWorthKeeping() throws {
    let buffer = darkFrame(at: 0).pixelBuffer
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
    let last = 191 * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) + 319
    luma.storeBytes(of: 19, toByteOffset: last, as: UInt8.self)
    #expect(PixelBuffers.isBlack(buffer))
    luma.storeBytes(of: 20, toByteOffset: last, as: UInt8.self)
    #expect(!PixelBuffers.isBlack(buffer))
}

@Test func aVeryDarkColorIsNotBlack() throws {
    let buffer = darkFrame(at: 0).pixelBuffer
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
    chroma.storeBytes(of: 140, as: UInt8.self)
    #expect(!PixelBuffers.isBlack(buffer))
}

@Test func theDesktopDuringAnUpdateIsNotDropped() async {
    let stage = Stage([window(8)])
    let flow = flow(on: stage)
    await flow.started(plan: plan(), displays: [1])

    stage.set(at(2))
    _ = await flow.surveyed(startedAt: at(1), plan: plan(listing: [10, 50]), displays: [1]) { _ in
        #expect(sight(flow) == .something)
        stage.show([window(9, of: 99)])
        #expect(sight(flow) == .unsure)
        return true
    }
    #expect(sight(flow) == .unsure)
    stage.set(at(2.2))
    #expect(sight(flow) == .nothing)
}

@Test func theLastPictureBeforeAShorterListIsNotDropped() async {
    let stage = Stage([window(8, of: 99, at: display)])
    let flow = flow(on: stage)
    await flow.started(plan: plan(listing: [10, 99]), displays: [1])

    stage.set(at(2))
    _ = await flow.surveyed(startedAt: at(1), plan: plan(listing: [10, 50]), displays: [1]) { _ in
        #expect(sight(flow) == .unsure)
        return true
    }
    #expect(sight(flow) == .unsure)
    stage.set(at(2.2))
    #expect(sight(flow) == .nothing)
}
