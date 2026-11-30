import CoreVideo
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

/// An encoder that encodes nothing. `finish` fails as many times as asked.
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
        restartTiming: RestartTiming(first: 1, longest: 2, wait: restartGate.wait)
    )
}

/// ScreenCaptureKit ends the stream on its own: the status line says so
/// instead of "recording", the open segment is saved, and the recorder
/// starts the source again.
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

/// One failed save shows in the status line, and the next good save
/// clears it.
@Test func aSaveThatWorksClearsTheLastFailure() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let frames = recorder(test, source: source, failingSaves: 1)
    try await frames.start()

    // Each frame lands in a new segment, which saves the one before.
    await source.send(squareFrame(x: 0, at: 1))
    await source.send(squareFrame(x: 100, at: 400))
    try await waitUntil { await frames.frameCounts().seen == 2 }
    #expect(await frames.statusLine().contains("could not save video"))

    await source.send(squareFrame(x: 200, at: 800))
    try await waitUntil { await frames.frameCounts().segmentsSaved == 1 }
    #expect(await !frames.statusLine().contains("could not save video"))
    await frames.stop()
}
