import CoreVideo
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private final class SteadyEncoder: VideoSegmentEncoder, @unchecked Sendable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool { true }

    func finish(at offset: TimeInterval) async throws -> Data { Data("movie".utf8) }

    func cancel() {}
}

private final class RestartSteps: @unchecked Sendable {
    private let lock = NSLock()
    private var delays: [TimeInterval] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var requested: [TimeInterval] { lock.withLock { delays } }

    func wait(_ seconds: TimeInterval) async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                delays.append(seconds)
                waiting.append(continuation)
            }
        }
    }

    func release() {
        let held = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { waiting = [] }
            return waiting
        }
        held.forEach { $0.resume() }
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private let origin = ContinuousClock.now
    private var seconds: TimeInterval = 0

    func instant() -> ContinuousClock.Instant {
        lock.withLock { origin.advanced(by: .seconds(seconds)) }
    }

    func date() -> Date {
        lock.withLock { moment(seconds) }
    }

    var elapsed: TimeInterval { lock.withLock { seconds } }

    func advance(_ amount: TimeInterval) {
        lock.withLock { seconds += amount }
    }
}

private struct StartRefused: Error {}

private actor CycleSource: FrameSource {
    private(set) var starts = 0
    private(set) var running = 0
    private(set) var mostRunning = 0
    private var refusals = 0
    private var onFrame: (@Sendable (ScreenFrame) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?

    func refuseStarts(_ count: Int) {
        refusals = count
    }

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        starts += 1
        if refusals > 0 {
            refusals -= 1
            throw StartRefused()
        }
        running += 1
        mostRunning = max(mostRunning, running)
        self.onFrame = onFrame
        self.onStop = onStop
    }

    func stop() async {
        running = max(0, running - 1)
        onFrame = nil
        onStop = nil
    }

    func stopByItself(_ reason: String) {
        onStop?(reason)
    }

    func send(_ frame: ScreenFrame) {
        onFrame?(frame)
    }
}

private struct Harness {
    let test: VisualTestFolder
    let source: CycleSource
    let steps: RestartSteps
    let clock: TestClock
    let frames: FrameRecorder

    init(longest: TimeInterval = 8) throws {
        let test = try VisualTestFolder()
        let source = CycleSource()
        let steps = RestartSteps()
        let clock = TestClock()
        self.test = test
        self.source = source
        self.steps = steps
        self.clock = clock
        frames = FrameRecorder(
            context: test.context,
            source: source,
            frontWindow: FakeFrontWindow(),
            segmentDuration: 300,
            now: { clock.date() },
            makeEncoder: { SteadyEncoder(width: $0, height: $1) },
            restartTiming: RestartTiming(
                first: 1,
                longest: longest,
                wait: steps.wait,
                healthyRun: 10,
                clock: { clock.instant() }
            )
        )
    }

    func keepAFrame() async throws {
        let kept = await frames.frameCounts().kept
        clock.advance(1)
        let x = (kept % 8) * 20
        await source.send(squareFrame(x: x, at: clock.elapsed))
        try await waitUntil { await frames.frameCounts().kept == kept + 1 }
    }

    func stopAndRestart(_ reason: String = "the stream stopped", after seconds: TimeInterval = 1)
        async throws
    {
        let asked = steps.requested.count
        let starts = await source.starts
        clock.advance(seconds)
        await source.stopByItself(reason)
        try await waitUntil { steps.requested.count == asked + 1 }
        steps.release()
        try await waitUntil { await source.starts == starts + 1 }
    }
}

@Test func aStreamThatDiesRightAfterEachStartWaitsLongerEachTime() async throws {
    let run = try Harness()
    try await run.frames.start()
    for _ in 0..<5 {
        try await run.keepAFrame()
        try await run.stopAndRestart()
    }

    #expect(run.steps.requested == [1, 2, 4, 8, 8])
    #expect(await run.frames.frameCounts().kept == 5)
    #expect(await run.source.starts == 6)
    #expect(await run.source.mostRunning == 1)
    await run.frames.stop()
    #expect(await run.source.running == 0)
}

@Test func aStreamMacOSStopsAnsweringKeepsItsVideoAndWaitsLongerEachTime() async throws {
    let run = try Harness()
    let reason = FrameSourceError.notAnswering.description
    try await run.frames.start()
    for saved in 1...4 {
        try await run.keepAFrame()
        try await run.stopAndRestart(reason, after: 25)
        #expect(await run.frames.frameCounts().segmentsSaved == saved)
    }
    #expect(run.steps.requested == [1, 2, 4, 8])

    try await run.keepAFrame()
    try await run.stopAndRestart(reason, after: 61)
    #expect(run.steps.requested == [1, 2, 4, 8, 1])
    await run.frames.stop()
}

@Test func shortProductiveRunsUseAShorterCapThanRepeatedImmediateFailures() async throws {
    let run = try Harness(longest: 60)
    try await run.frames.start()
    for seconds in [1.0, 1, 1, 1, 1, 1, 1, 3, 5, 9.99, 2.99, 10] {
        try await run.stopAndRestart(after: seconds)
    }
    #expect(run.steps.requested == [1, 2, 4, 8, 16, 32, 60, 15, 15, 15, 60, 1])
    #expect(await run.source.mostRunning == 1)
    await run.frames.stop()
}

@Test func aStreamThatRanForAWhileRestartsQuicklyAgain() async throws {
    let run = try Harness()
    try await run.frames.start()
    try await run.keepAFrame()
    try await run.stopAndRestart()
    try await run.keepAFrame()
    try await run.stopAndRestart()
    try await run.keepAFrame()
    try await run.stopAndRestart(after: 10)
    try await run.keepAFrame()
    try await run.stopAndRestart()

    #expect(run.steps.requested == [1, 2, 1, 2])
    try await waitUntil { await run.frames.statusLine().hasPrefix("recording") }
    #expect(await run.frames.statusLine().hasPrefix("recording"))
    #expect(await run.source.mostRunning == 1)
    await run.frames.stop()
}

@Test func startsThatKeepFailingBackOffAndAWorkingStartRecovers() async throws {
    let run = try Harness()
    await run.source.refuseStarts(3)
    try await run.frames.start()
    for attempt in 1...3 {
        try await waitUntil { run.steps.requested.count == attempt }
        #expect(await run.frames.statusLine().contains("trying again in"))
        run.steps.release()
        try await waitUntil { await run.source.starts == attempt + 1 }
    }
    try await waitUntil { await run.frames.statusLine().hasPrefix("recording") }
    #expect(run.steps.requested == [1, 2, 4])
    #expect(await run.source.running == 1)

    try await run.keepAFrame()
    try await run.stopAndRestart(after: 10)
    #expect(run.steps.requested == [1, 2, 4, 1])
    #expect(await run.source.mostRunning == 1)
    await run.frames.stop()
}

@Test(arguments: [
    ScreenCaptureFrameSource.displaysChanged, ScreenCaptureFrameSource.filterWayChanged,
])
func aDisplayChangeRestartsSoonWithoutAddingToTheFailures(reason: String) async throws {
    let run = try Harness()
    try await run.frames.start()
    try await run.keepAFrame()
    try await run.stopAndRestart()
    try await run.keepAFrame()
    try await run.stopAndRestart()
    try await run.keepAFrame()
    try await run.stopAndRestart(reason)
    try await run.keepAFrame()
    try await run.stopAndRestart()

    #expect(run.steps.requested == [1, 2, 1, 4])
    #expect(await run.source.mostRunning == 1)
    await run.frames.stop()
}

@Test func stoppingWhileARestartWaitsStartsNothingAndLeavesNoStreamRunning() async throws {
    let run = try Harness()
    try await run.frames.start()
    try await run.keepAFrame()
    await run.source.stopByItself("the stream stopped")
    try await waitUntil { run.steps.requested.count == 1 }
    #expect(await run.source.running == 0)

    await run.frames.stop()
    run.steps.release()
    try await waitUntil(within: 0.5) { await run.source.starts > 1 }

    #expect(await run.source.starts == 1)
    #expect(await run.source.running == 0)
    #expect(await run.frames.statusLine() == "stopped")
}

@Test(.timeLimit(.minutes(10)))
func picturesComeBackAfterEveryInterruptionHoweverMany() async throws {
    let run = try Harness()
    try await run.frames.start()
    for count in 1...25 {
        try await run.keepAFrame()
        try #require(await run.frames.frameCounts().kept == count)
        try await run.stopAndRestart("macOS dropped the capture")
        try #require(await run.source.starts == count + 1)
    }
    try await run.keepAFrame()
    #expect(await run.frames.frameCounts().kept == 26)
    #expect(run.steps.requested.max() == 8)
    #expect(await run.frames.frameCounts().segmentsSaved == 25)
    #expect(await run.source.mostRunning == 1)
    await run.frames.stop()
}
