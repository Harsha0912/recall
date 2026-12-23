import CoreGraphics
import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallScreen

private let display = CGRect(x: 0, y: 0, width: 640, height: 384)
private let boardFrame = CGRect(x: 20, y: 20, width: 200, height: 120)
private let board = WindowPlace(processID: 42, frame: boardFrame, title: "Board")
private let shown = ShownWindow(windowID: 9, place: board)

private struct ShownWindow {
    var windowID: UInt32
    var place: WindowPlace
}

private func released(
    at seconds: TimeInterval,
    x: Int = 20,
    front: ShownWindow? = shown,
    included: Set<Int32> = [42],
    leftOut: Set<UInt32> = []
) -> ScreenFrame {
    var frame = squareFrame(x: x, at: seconds)
    frame.filter = FilterInEffect(includedProcessIDs: included, exceptedWindowIDs: leftOut)
    frame.front = front.map { FrameFront(windowID: $0.windowID, place: $0.place, display: display) }
    return frame
}

private func ask(
    _ place: WindowPlace = board,
    after seconds: TimeInterval? = nil
) -> WindowRequest {
    WindowRequest(windowID: 9, place: place, notBefore: seconds.map(moment) ?? .distantPast)
}

@Test func aFrameThatDidNotComeThroughTheHoldIsNeverKept() {
    let frames = RecentFrames()
    var unstamped = squareFrame(x: 20, at: 1)
    frames.keep(unstamped)
    #expect(frames.latestPictureTime(for: ask()) == nil)

    unstamped.front = FrameFront(windowID: 9, place: board, display: display)
    frames.keep(unstamped)
    #expect(frames.latestPictureTime(for: ask()) == nil)
    #expect(frames.keptCount == 0)
}

@Test func aFrameWhoseFilterHidesTheFrontWindowIsNotKept() {
    let frames = RecentFrames()
    frames.keep(released(at: 1, included: [7]))
    #expect(frames.latestPictureTime(for: ask()) == nil)
    frames.keep(released(at: 2, leftOut: [9]))
    #expect(frames.latestPictureTime(for: ask()) == nil)
    frames.keep(released(at: 3))
    #expect(frames.latestPictureTime(for: ask()) == moment(3))
}

@Test func aKeptFrameIsOnlyGivenToTheSameWindow() {
    let frames = RecentFrames()
    frames.keep(released(at: 3))

    let moved = WindowPlace(processID: 42, frame: boardFrame.offsetBy(dx: 1, dy: 1), title: "Board")
    #expect(frames.latestPictureTime(for: ask(moved)) == moment(3))
    let otherApp = WindowPlace(processID: 43, frame: boardFrame, title: "Board")
    #expect(frames.latestPictureTime(for: ask(otherApp)) == nil)
    let otherPlace = WindowPlace(
        processID: 42,
        frame: boardFrame.offsetBy(dx: 30, dy: 0),
        title: "Board"
    )
    #expect(frames.latestPictureTime(for: ask(otherPlace)) == nil)
    let otherTab = WindowPlace(processID: 42, frame: boardFrame, title: "Bank")
    #expect(frames.latestPictureTime(for: ask(otherTab)) == nil)
    #expect(frames.latestPictureTime(for: ask(after: 3)) == nil)
}

@Test func identicalWindowsRequireOneUnambiguousFrontIDAndItsOwnFrame() {
    let first = OnScreenWindow(windowID: 9, processID: 42, title: "Board", frame: boardFrame)
    var second = first
    second.windowID = 10
    #expect(RecentFrames.uniqueFrontID(for: board, in: []) == nil)
    #expect(RecentFrames.uniqueFrontID(for: board, in: [first, second]) == nil)
    #expect(RecentFrames.uniqueFrontID(for: board, in: [second]) == 10)

    let frames = RecentFrames()
    frames.keep(released(at: 3))
    let request = WindowRequest(windowID: 10, place: board, notBefore: .distantPast)
    #expect(frames.latestPictureTime(for: request) == nil)
    #expect(frames.picture(for: request) == nil)
    frames.keep(released(at: 4, front: ShownWindow(windowID: 10, place: board)))
    #expect(frames.picture(for: request)?.capturedAt == moment(4))
}

@Test func thePictureIsTheFrontWindowCutOutOfTheFrame() throws {
    let frames = RecentFrames()
    frames.keep(released(at: 3))

    let picture = try #require(frames.picture(for: ask()))
    #expect(picture.image.width == 100)
    #expect(picture.image.height == 60)
    #expect(picture.capturedAt == moment(3))
}

@Test func noFrontWindowForgetsTheDisplaysFrame() {
    let frames = RecentFrames()
    frames.keep(released(at: 3))
    frames.keep(released(at: 4, front: nil))
    #expect(frames.latestPictureTime(for: ask()) == nil)
}

@Test func theHoldStampsTheFrontWindowAndDisplayOnAReleasedFrame() async throws {
    let window = OnScreenWindow(windowID: 9, processID: 42, title: "Board", frame: boardFrame)
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: .defaults,
        ledger: FrameLedger(),
        listWindows: { [window] }
    )
    let start = ContinuousClock.now
    let plan = CaptureFilterPlan(includedProcessIDs: [42], exceptedWindowIDs: [])
    await flow.started(plan: plan, displays: [1])
    var frame = squareFrame(x: 20, at: 1)
    frame.heldAt = start
    _ = flow.arrived(frame, onDisplayAt: display)
    let result = await flow.surveyed(
        startedAt: start + .seconds(1),
        plan: plan,
        displays: [1]
    ) { _ in true }

    let out = try #require(result.released.first)
    #expect(out.front == FrameFront(windowID: 9, place: board, display: display))
    let frames = RecentFrames()
    frames.keep(out)
    #expect(frames.latestPictureTime(for: ask()) == moment(1))
}

private func recorder(
    _ test: VisualTestFolder,
    source: FakeFrameSource,
    frontWindow: FakeFrontWindow,
    frames: RecentFrames,
    away: OCRAwayFlag = OCRAwayFlag()
) -> FrameRecorder {
    FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: frontWindow,
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: makeHEVCEncoder,
        isAway: { away.value },
        recentFrames: frames
    )
}

private final class OCRAwayFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false

    var value: Bool { lock.withLock { on } }

    func set(_ value: Bool) {
        lock.withLock { on = value }
    }
}

@Test func theRecorderKeepsOnlyFramesThatPassedTheFrontWindowCheck() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let front = FakeFrontWindow()
    let frames = RecentFrames()
    let visual = recorder(test, source: source, frontWindow: front, frames: frames)
    try await visual.start()

    await source.send(released(at: 1))
    try await waitUntil { await visual.frameCounts().kept == 1 }
    #expect(frames.latestPictureTime(for: ask()) == moment(1))

    front.set(.blockedHost("bank.example"))
    await source.send(released(at: 2))
    try await waitUntil { await visual.frameCounts().seen == 2 }
    #expect(frames.latestPictureTime(for: ask()) == nil)

    front.set(nil)
    await source.send(released(at: 3))
    try await waitUntil { await visual.frameCounts().kept == 2 }
    #expect(frames.picture(for: ask(after: 2))?.capturedAt == moment(3))

    await source.send(released(at: 4))
    try await waitUntil { await visual.frameCounts().skippedUnchanged == 1 }
    #expect(frames.latestPictureTime(for: ask()) == moment(3))

    await source.send(released(at: 5, x: 90))
    try await waitUntil { await visual.frameCounts().kept == 3 }
    #expect(frames.latestPictureTime(for: ask()) == moment(5))

    await visual.stop()
    #expect(frames.keptCount == 0)
}

@Test func theRecorderKeepsNoFrameWhileAway() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = RecentFrames()
    let away = OCRAwayFlag()
    let visual = recorder(
        test,
        source: source,
        frontWindow: FakeFrontWindow(),
        frames: frames,
        away: away
    )
    try await visual.start()
    await source.send(released(at: 1))
    try await waitUntil { await visual.frameCounts().kept == 1 }

    away.set(true)
    await source.send(released(at: 2))
    try await waitUntil { await visual.frameCounts().seen == 2 }

    #expect(frames.keptCount == 0)
    away.set(false)
    await source.send(released(at: 3))
    try await waitUntil { await visual.frameCounts().kept == 2 }
    #expect(frames.picture(for: ask(after: 2))?.capturedAt == moment(3))
    await visual.stop()
}

@Test func theRecorderForgetsFramesWhenPausedOrSwitchedToTextOnly() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = RecentFrames()
    let visual = recorder(test, source: source, frontWindow: FakeFrontWindow(), frames: frames)
    try await visual.start()
    await source.send(released(at: 1))
    try await waitUntil { await visual.frameCounts().kept == 1 }
    #expect(frames.keptCount == 1)

    await visual.apply(RecordingState(paused: true))
    #expect(frames.keptCount == 0)

    await visual.apply(RecordingState())
    await source.send(released(at: 2))
    try await waitUntil { await visual.frameCounts().kept == 2 }
    #expect(frames.keptCount == 1)
    await visual.apply(RecordingState(visualRecordEnabled: false))
    #expect(frames.keptCount == 0)

    await visual.discardBuffered()
    await visual.stop()
}

@Test func aDeleteForgetsTheKeptFrames() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = RecentFrames()
    let visual = recorder(test, source: source, frontWindow: FakeFrontWindow(), frames: frames)
    try await visual.start()
    await source.send(released(at: 1))
    try await waitUntil { await visual.frameCounts().kept == 1 }

    await visual.discardBuffered()

    #expect(frames.keptCount == 0)
    await visual.stop()
}

@Test func withTheVisualRecordOffNoFrameIsEverKept() async throws {
    let test = try VisualTestFolder(visualRecord: VisualRecordSettings(enabled: false))
    let source = FakeFrameSource()
    let frames = RecentFrames()
    let visual = recorder(test, source: source, frontWindow: FakeFrontWindow(), frames: frames)
    try await visual.start()
    await source.send(released(at: 1))

    #expect(await source.startCount == 0)
    #expect(frames.keptCount == 0)
}

@Test func browserVerificationSeparatesFrameRejections() {
    #expect(RecentFrames().verification == nil)
    let counts = BrowserReadCounts()
    let frames = RecentFrames(verification: counts)
    frames.keep(released(at: 1, leftOut: [9]))
    #expect(frames.browserPictureTime(for: ask()) == nil)
    frames.keep(released(at: 2))
    #expect(frames.browserPictureTime(for: ask(after: 2)) == nil)
    let other = WindowPlace(processID: 42, frame: boardFrame, title: "Different page")
    #expect(frames.browserPictureTime(for: ask(other)) == nil)
    #expect(frames.browserPictureTime(for: ask(after: 1)) == moment(2))
    #expect(
        counts.summary == "Verification browser noFrame=1 windowMismatch=1 stale=1 allFiltered=1"
    )
}
