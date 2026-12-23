import CoreGraphics
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallScreen

let joinDisplay = CGRect(x: 0, y: 0, width: 640, height: 384)
let browserPlace = WindowPlace(
    processID: 42,
    frame: CGRect(x: 20, y: 20, width: 200, height: 120),
    title: "Generated page"
)
private let clockStart = ContinuousClock.now

private func held(_ seconds: Double) -> ContinuousClock.Instant {
    clockStart + .milliseconds(Int((seconds * 1_000).rounded()))
}

final class JoinClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = clockStart

    var now: ContinuousClock.Instant { lock.withLock { time } }

    func set(_ seconds: Double) {
        lock.withLock { time = held(seconds) }
    }
}

private func browserPlan(addressRead: Bool) -> CaptureFilterPlan {
    var plan = CaptureFilterPlan(includedProcessIDs: [42], exceptedWindowIDs: [])
    plan.browserProcessIDs = [42]
    if addressRead { plan.clearedBrowserWindows[9] = browserPlace.title }
    return plan
}

private func browserWindow() -> OnScreenWindow {
    OnScreenWindow(
        windowID: 9,
        processID: browserPlace.processID,
        title: browserPlace.title,
        frame: browserPlace.frame
    )
}

func pictureRequest() -> WindowRequest {
    WindowRequest(windowID: 9, place: browserPlace, notBefore: .distantPast)
}

actor FlowFrameSource: FrameSource {
    private let plan: CaptureFilterPlan
    private let windows: [OnScreenWindow]
    private let clock: JoinClock?
    private var flow: FrameFlow?
    private var deliver: (@Sendable (ScreenFrame) -> Void)?
    private(set) var settings: FrameSourceSettings?
    private(set) var startCount = 0

    init(plan: CaptureFilterPlan, windows: [OnScreenWindow], clock: JoinClock? = nil) {
        self.plan = plan
        self.windows = windows
        self.clock = clock
    }

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        startCount += 1
        self.settings = settings
        let windows = windows
        let clock = clock
        let flow = FrameFlow(
            maxFramesPerSecond: settings.maxFramesPerSecond,
            displays: 1,
            exclusions: settings.exclusions,
            ledger: settings.ledger,
            listWindows: { windows },
            now: { clock?.now ?? ContinuousClock.now }
        )
        await flow.started(plan: plan, displays: [1])
        self.flow = flow
        deliver = onFrame
    }

    func stop() async {
        await flow?.stopped()
        flow = nil
        deliver = nil
    }

    func show(x: Int, at seconds: Double) {
        var frame = squareFrame(x: x, at: seconds)
        frame.heldAt = held(seconds)
        _ = flow?.arrived(frame, onDisplayAt: joinDisplay)
    }

    @discardableResult
    func showFill(
        x: Int,
        requestedAt request: Double,
        at seconds: Double,
        ticketed: Bool = true
    ) -> Bool {
        guard let flow else { return false }
        clock?.set(request)
        let ticket = flow.fillTicket(onDisplay: 1, at: joinDisplay)
        clock?.set(seconds)
        guard let ticket else { return false }
        var frame = squareFrame(x: x, at: request)
        frame.origin = .snapshot
        frame.fillTicket = ticketed ? ticket : nil
        frame.heldAt = held(seconds)
        _ = flow.arrived(frame, onDisplayAt: joinDisplay)
        return true
    }

    func survey(
        startedAt seconds: Double,
        to target: CaptureFilterPlan? = nil,
        applying: Bool = true
    ) async {
        guard let flow else { return }
        clock?.set(seconds)
        let result = await flow.surveyed(
            startedAt: held(seconds),
            plan: target ?? plan,
            displays: [1]
        ) { _ in applying }
        for frame in result.released {
            deliver?(frame)
        }
    }
}

struct JoinRig {
    let test: VisualTestFolder
    let ledger = FrameLedger()
    let recent = RecentFrames()
    let front = FakeFrontWindow()
    let recorder: FrameRecorder

    init(source: any FrameSource) throws {
        test = try VisualTestFolder()
        recorder = FrameRecorder(
            context: test.context,
            source: source,
            frontWindow: front,
            segmentDuration: 300,
            now: { moment(100) },
            makeEncoder: makeHEVCEncoder,
            ledger: ledger,
            recentFrames: recent
        )
    }

    func savedFrames() throws -> [FrameRecord] {
        try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
    }

    func savedSegments() throws -> [VideoSegment] {
        try test.context.database.video.segments(from: .distantPast, to: .distantFuture)
    }

    func mediaFiles() -> [String] {
        test.allFiles().filter { !$0.hasPrefix("recall.db") }
    }
}

@Test func byDefaultTheGateLeavesAnUnreadBrowserAddressOutOfEveryOutput() async throws {
    let unread = FlowFrameSource(plan: browserPlan(addressRead: false), windows: [browserWindow()])
    let rig = try JoinRig(source: unread)
    try await rig.recorder.start()
    for second in 0..<3 {
        await unread.show(x: second * 90, at: Double(second))
    }
    await unread.survey(startedAt: 5)
    #expect(rig.recent.keptCount == 0)
    await rig.recorder.stop()

    #expect(rig.ledger.snapshot.received == 3)
    #expect(rig.ledger.snapshot.drops[.unjudgedWindow] == 3)
    #expect(await rig.recorder.frameCounts().seen == 0)
    #expect(try rig.savedSegments().isEmpty)
    #expect(try rig.savedFrames().isEmpty)
    #expect(rig.mediaFiles().isEmpty)

    let read = FlowFrameSource(plan: browserPlan(addressRead: true), windows: [browserWindow()])
    let control = try JoinRig(source: read)
    try await control.recorder.start()
    for second in 0..<3 {
        await read.show(x: second * 90, at: Double(second))
    }
    await read.survey(startedAt: 5)
    try await waitUntil { await control.recorder.frameCounts().kept == 3 }
    #expect(control.recent.latestPictureTime(for: pictureRequest()) == moment(2))
    await control.recorder.stop()
    #expect(try control.savedFrames().count == 3)
    #expect(try control.savedSegments().count == 1)
}

@Test func byDefaultAnUnreadAddressInFrontIsDroppedAndCountedAtTheRecorder() async throws {
    let read = FlowFrameSource(plan: browserPlan(addressRead: true), windows: [browserWindow()])
    let rig = try JoinRig(source: read)
    try await rig.recorder.start()
    rig.front.set(.browserURLUnavailable)
    for second in 0..<3 {
        await read.show(x: second * 90, at: Double(second))
    }
    await read.survey(startedAt: 5)
    try await waitUntil { await rig.recorder.frameCounts().seen == 3 }

    let dropped = await rig.recorder.frameCounts()
    #expect(dropped.kept == 0)
    #expect(dropped.droppedForPrivacy == 3)
    #expect(rig.ledger.snapshot.drops[.browserAddressUnavailable] == 3)
    #expect(rig.recent.keptCount == 0)

    rig.front.set(nil)
    await read.show(x: 300, at: 6)
    await read.survey(startedAt: 8)
    try await waitUntil { await rig.recorder.frameCounts().kept == 1 }
    #expect(rig.recent.latestPictureTime(for: pictureRequest()) == moment(6))
    await rig.recorder.stop()

    #expect(try rig.savedFrames().map(\.capturedAt) == [moment(6)])
    #expect(try rig.savedSegments().count == 1)
}

@Test func aSavedSegmentHasRowsAndOneSealedMovieAndNoProvenancePage() async throws {
    let read = FlowFrameSource(plan: browserPlan(addressRead: true), windows: [browserWindow()])
    let rig = try JoinRig(source: read)
    try await rig.recorder.start()
    for second in 0..<3 {
        await read.show(x: second * 90, at: Double(second))
    }
    await read.survey(startedAt: 5)
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    await rig.recorder.stop()

    let segments = try rig.savedSegments()
    #expect(segments.count == 1)
    #expect(try rig.savedFrames().map(\.offsetMilliseconds) == [0, 1_000, 2_000])
    let files = rig.mediaFiles()
    #expect(files.count == 1)
    #expect(files.allSatisfy { $0.hasPrefix("media/video/") && $0.hasSuffix(".mp4.enc") })
    #expect(files == segments.map(\.file))
    #expect(await rig.recorder.frameCounts().segmentsSaved == 1)
}

private func steadyState(paused: Bool = false) -> RecordingState {
    var state = RecordingState(paused: paused)
    state.visualTrial = VisualTrial(steadySampling: true)
    return state
}

@Test func theTrialReachesTheSourceAndAChangeRestartsCaptureOnceKeepingFrames() async throws {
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
    #expect(await source.settings?.trial == .off)
    await source.send(squareFrame(x: 0, at: 0))
    await source.send(squareFrame(x: 100, at: 2))
    try await waitUntil { await recorder.frameCounts().kept == 2 }

    await recorder.apply(steadyState())
    #expect(await source.startCount == 2)
    #expect(await source.stopCount == 1)
    #expect(await source.settings?.trial == VisualTrial(steadySampling: true))
    #expect(await source.settings?.maxFramesPerSecond == 1)
    #expect(await recorder.frameCounts().segmentsSaved == 1)
    let video = test.context.database.video
    #expect(try video.frames(from: .distantPast, to: .distantFuture).count == 2)

    await recorder.apply(steadyState())
    #expect(await source.startCount == 2)

    await source.send(squareFrame(x: 200, at: 4))
    try await waitUntil { await recorder.frameCounts().kept == 3 }
    await recorder.apply(RecordingState())
    #expect(await source.startCount == 3)
    #expect(await source.settings?.trial == .off)
    await recorder.stop()
    #expect(try video.segments(from: .distantPast, to: .distantFuture).count == 2)
    #expect(try video.frames(from: .distantPast, to: .distantFuture).count == 3)
}

@Test func aTrialChangedWhilePausedTakesEffectOnlyAtResume() async throws {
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
    await source.send(squareFrame(x: 0, at: 0))
    try await waitUntil { await recorder.frameCounts().kept == 1 }

    await recorder.apply(RecordingState(paused: true))
    #expect(await source.stopCount == 1)
    await recorder.apply(steadyState(paused: true))
    #expect(await source.startCount == 1)
    #expect(await source.stopCount == 1)

    await recorder.apply(steadyState())
    #expect(await source.startCount == 2)
    #expect(await source.settings?.trial == VisualTrial(steadySampling: true))
    await recorder.stop()
    let video = test.context.database.video
    #expect(try video.segments(from: .distantPast, to: .distantFuture).isEmpty)
    #expect(test.allFiles().allSatisfy { $0.hasPrefix("recall.db") })
}

actor HeldStopSource: FrameSource {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var stopAsked = false
    private var holdsStop = false
    private var held: CheckedContinuation<Void, Never>?

    func holdNextStop() {
        holdsStop = true
    }

    func releaseStop() {
        held?.resume()
        held = nil
    }

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        startCount += 1
    }

    func stop() async {
        stopCount += 1
        stopAsked = true
        guard holdsStop else { return }
        holdsStop = false
        await withCheckedContinuation { held = $0 }
    }
}

@Test func aPauseDuringATrialRestartNeverStartsCaptureAgain() async throws {
    let test = try VisualTestFolder()
    let source = HeldStopSource()
    let recorder = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) }
    )
    try await recorder.start()
    #expect(await source.startCount == 1)
    await source.holdNextStop()

    let change = Task { await recorder.apply(steadyState()) }
    try await waitUntil { await source.stopAsked }
    let pause = Task { await recorder.apply(steadyState(paused: true)) }
    try await waitUntil { await recorder.statusLine() == "paused" }
    await source.releaseStop()
    await change.value
    await pause.value

    #expect(await source.startCount == 1)
    #expect(await source.stopCount == 1)

    await recorder.apply(steadyState())
    #expect(await source.startCount == 2)
}

@Test func steadySamplingKeepsOneFramePerSecondBelowTheConfiguredRate() async throws {
    let test = try VisualTestFolder(visualRecord: VisualRecordSettings(maxFramesPerSecond: 0.5))
    let source = FakeFrameSource()
    let recorder = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) }
    )
    await recorder.apply(steadyState())
    try await recorder.start()
    #expect(await source.settings?.maxFramesPerSecond == 1)
    for second in 0..<3 {
        await source.send(squareFrame(x: second * 90, at: Double(second)))
    }
    try await waitUntil {
        let counts = await recorder.frameCounts()
        return counts.seen == 3 && counts.kept == 3
    }
    #expect(await recorder.frameCounts().kept == 3)

    await recorder.apply(RecordingState())
    #expect(await source.settings?.maxFramesPerSecond == 0.5)
    for second in 10..<12 {
        await source.send(squareFrame(x: (second - 10) * 90, at: Double(second)))
    }
    try await waitUntil { await recorder.frameCounts().seen == 5 }
    #expect(await recorder.frameCounts().kept == 4)
    await recorder.stop()
}

@Test func aRecordingWithAnOldListKeepsNothingMoreAndStartsAgain() async throws {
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
    await source.send(squareFrame(x: 0, at: 0))
    try await waitUntil { await recorder.frameCounts().kept == 1 }

    test.context.exclusions.replace(bundleIDs: ["com.example.New"], hosts: [])
    await source.send(squareFrame(x: 100, at: 2))
    await recorder.apply(RecordingState())
    #expect(await recorder.frameCounts().kept == 1)
    #expect(await source.startCount == 2)
    #expect(await source.stopCount == 1)
    #expect(await source.settings?.exclusions.bundleIDs == ["com.example.New"])

    await source.send(squareFrame(x: 200, at: 4))
    try await waitUntil { await recorder.frameCounts().kept == 2 }
    await recorder.apply(RecordingState())
    #expect(await source.startCount == 2)
    await recorder.stop()
    #expect(
        try test.context.database.video.frames(from: .distantPast, to: .distantFuture).count == 2
    )
}
