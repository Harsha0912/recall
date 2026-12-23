import CoreVideo
import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallScreen

private final class FlakyEncoder: VideoSegmentEncoder, @unchecked Sendable {
    let width: Int
    let height: Int
    private let failures: FailureCount

    init(width: Int, height: Int, failures: FailureCount) {
        self.width = width
        self.height = height
        self.failures = failures
    }

    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool { true }

    func finish(at offset: TimeInterval) async throws -> Data {
        if failures.takeOne() { throw CocoaError(.fileWriteOutOfSpace) }
        return Data("movie".utf8)
    }

    func cancel() {}
}

private final class FailureCount: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int

    init(_ left: Int) { self.left = left }

    func takeOne() -> Bool {
        lock.withLock {
            guard left > 0 else { return false }
            left -= 1
            return true
        }
    }
}

private final class RestartGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait(_ seconds: TimeInterval) async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if isOpen { return true }
                waiting.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let held = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiting = [] }
            return waiting
        }
        held.forEach { $0.resume() }
    }
}

private func recorder(
    _ test: VisualTestFolder,
    source: FakeFrameSource,
    failingSaves: Int = 0,
    restartGate: RestartGate = RestartGate()
) -> FrameRecorder {
    let failures = FailureCount(failingSaves)
    return FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: { FlakyEncoder(width: $0, height: $1, failures: failures) },
        restartTiming: RestartTiming(first: 1, longest: 2, wait: restartGate.wait),
        ledger: ledgerWhereNoTimePasses()
    )
}

@Test func aStreamThatStopsByItselfShowsInTheStatusAndStartsAgain() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let gate = RestartGate()
    let frames = recorder(test, source: source, restartGate: gate)
    try await frames.start()
    await source.send(squareFrame(x: 0, at: 1))
    try await waitUntil { await frames.frameCounts().kept == 1 }

    await source.stopByItself("the user stopped sharing")
    try await waitUntil { await frames.statusLine().contains("trying again in") }
    #expect(await frames.statusLine() == "stopped (the user stopped sharing), trying again in 1 s")
    #expect(await frames.frameCounts().segmentsSaved == 1)
    #expect(await source.startCount == 1)

    gate.open()
    try await waitUntil { await frames.statusLine().hasPrefix("recording") }
    #expect(await source.startCount == 2)
    #expect(await frames.statusLine().hasPrefix("recording"))
    await frames.stop()
}

@Test func aSaveThatWorksClearsTheLastFailure() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = recorder(test, source: source, failingSaves: 1)
    try await frames.start()

    await source.send(squareFrame(x: 0, at: 1))
    await source.send(squareFrame(x: 100, at: 400))
    try await waitUntil { await frames.statusLine().contains("could not save video") }
    #expect(await frames.statusLine().contains("could not save video"))

    await source.send(squareFrame(x: 200, at: 800))
    try await waitUntil { await frames.frameCounts().segmentsSaved == 1 }
    #expect(await !frames.statusLine().contains("could not save video"))
    await frames.stop()
}

private actor SlowStopSource: FrameSource {
    let stopGate = RestartGate()
    private(set) var startCount = 0
    private(set) var stopsStarted = 0
    private var onFrame: (@Sendable (ScreenFrame) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        startCount += 1
        self.onFrame = onFrame
        self.onStop = onStop
    }

    func stop() async {
        stopsStarted += 1
        await stopGate.wait(0)
        onFrame = nil
    }

    func stopByItself(_ reason: String) {
        onStop?(reason)
    }

    func send(_ frame: ScreenFrame) {
        onFrame?(frame)
    }
}

@Test func aStartDuringADisplayChangeStopWaitsForTheStopAndKeepsFrames() async throws {
    let test = try VisualTestFolder()
    let source = SlowStopSource()
    let frames = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: { FlakyEncoder(width: $0, height: $1, failures: FailureCount(0)) },
        restartTiming: RestartTiming(first: 1, longest: 2, wait: RestartGate().wait),
        ledger: ledgerWhereNoTimePasses()
    )
    try await frames.start()
    await source.stopByItself("the displays changed")
    try await waitUntil { await source.stopsStarted == 1 }

    let resume = Task { await frames.apply(RecordingState()) }
    try await Task.sleep(for: .milliseconds(500))
    #expect(await source.startCount == 1)
    source.stopGate.open()
    await resume.value

    #expect(await source.startCount == 2)
    await source.send(squareFrame(x: 0, at: 1))
    try await waitUntil { await frames.frameCounts().kept == 1 }
    #expect(await frames.frameCounts().kept == 1)
    #expect(await frames.statusLine().hasPrefix("recording"))
    await frames.stop()
}

@Test func aPauseDuringADisplayChangeStopThrowsTheOpenSegmentAway() async throws {
    let test = try VisualTestFolder()
    let source = SlowStopSource()
    let frames = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: { FlakyEncoder(width: $0, height: $1, failures: FailureCount(0)) },
        restartTiming: RestartTiming(first: 1, longest: 2, wait: RestartGate().wait)
    )
    try await frames.start()
    await source.send(squareFrame(x: 0, at: 1))
    try await waitUntil { await frames.frameCounts().kept == 1 }
    await source.stopByItself("the displays changed")
    try await waitUntil { await source.stopsStarted == 1 }

    let pause = Task { await frames.apply(RecordingState(paused: true)) }
    try await waitUntil { await frames.statusLine() == "paused" }
    source.stopGate.open()
    await pause.value

    let saved = try test.context.database.video.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.isEmpty)
    await frames.stop()
}
