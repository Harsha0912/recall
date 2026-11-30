import CoreVideo
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

/// An encoder that encodes nothing. Its first append waits until the test
/// lets it go, like the real encoder waiting to be ready for a frame, and
/// it remembers whether a frame went in after it was cancelled (the real
/// AVAssetWriter crashes then).
final class HoldingEncoder: VideoSegmentEncoder, @unchecked Sendable {
    let width: Int
    let height: Int
    private let gate: EncoderGate
    private let lock = NSLock()
    private var cancelled = false

    init(width: Int, height: Int, gate: EncoderGate) {
        self.width = width
        self.height = height
        self.gate = gate
    }

    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool {
        await gate.passThrough()
        lock.withLock {
            if cancelled { gate.noteAppendAfterCancel() }
        }
        return true
    }

    func finish(at offset: TimeInterval) async throws -> Data {
        Data("not a real movie".utf8)
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}

/// Holds the first append until `open()`, and counts misuse.
final class EncoderGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    private var isOpen = false
    private var held = false
    private var misuse = 0

    var isHolding: Bool { lock.withLock { waiting != nil } }
    var appendsAfterCancel: Int { lock.withLock { misuse } }

    func passThrough() async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if isOpen || held { return true }
                held = true
                waiting = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            isOpen = true
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume()
    }

    func noteAppendAfterCancel() {
        lock.withLock { misuse += 1 }
    }
}

private func holdingRecorder(
    _ test: VisualTestFolder,
    source: FakeFrameSource,
    gate: EncoderGate
) -> FrameRecorder {
    FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: { width, height in HoldingEncoder(width: width, height: height, gate: gate) }
    )
}

/// "Delete the last N minutes" while a frame is waiting in the encoder must
/// not cancel the encoder under that frame.
@Test func aDeleteWhileAFrameIsEncodingNeverCancelsUnderIt() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let gate = EncoderGate()
    let frames = holdingRecorder(test, source: source, gate: gate)
    try await frames.start()

    await source.send(squareFrame(x: 0, at: 1))
    try await waitUntil { gate.isHolding }
    #expect(gate.isHolding)
    await frames.discardBuffered()
    gate.open()
    try await waitUntil { await frames.frameCounts().seen == 1 }
    await frames.stop()

    #expect(gate.appendsAfterCancel == 0)
}

/// Frames captured before a delete, still waiting to be handled, are never
/// saved after it.
@Test func framesCapturedBeforeADeleteAreNeverSavedAfterIt() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let gate = EncoderGate()
    let frames = holdingRecorder(test, source: source, gate: gate)
    try await frames.start()

    await source.send(squareFrame(x: 0, at: 1))
    try await waitUntil { gate.isHolding }
    await source.send(squareFrame(x: 100, at: 2))
    // The delete comes at moment(100), after both frames were captured.
    await frames.discardBuffered()
    gate.open()
    try await waitUntil { await frames.frameCounts().seen == 2 }
    await frames.stop()

    let saved = try test.context.database.video.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.isEmpty)
}

/// The privacy answer is taken when a frame is captured. A frame captured
/// while a private window was in front is dropped even if the user has
/// switched away by the time the recorder gets to it.
@Test func thePrivacyCheckUsesTheMomentOfCapture() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let gate = EncoderGate()
    let frontWindow = FakeFrontWindow()
    let frames = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: frontWindow,
        segmentDuration: 300,
        now: { moment(0) },
        makeEncoder: { HoldingEncoder(width: $0, height: $1, gate: gate) }
    )
    try await frames.start()

    // The first frame keeps the recorder busy in the encoder.
    await source.send(squareFrame(x: 0, at: 1))
    try await waitUntil { gate.isHolding }
    frontWindow.set(.privateWindow)
    await source.send(squareFrame(x: 100, at: 2))
    frontWindow.set(nil)
    gate.open()
    try await waitUntil { await frames.frameCounts().seen == 2 }
    await frames.stop()

    let counts = await frames.frameCounts()
    #expect(counts.droppedForPrivacy == 1)
    #expect(counts.kept == 1)
}
