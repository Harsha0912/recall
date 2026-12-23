import CoreVideo
import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallScreen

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
        if !gate.holdFinish { await gate.passThrough() }
        lock.withLock {
            if cancelled { gate.noteAppendAfterCancel() }
        }
        return true
    }

    func finish(at offset: TimeInterval) async throws -> Data {
        if gate.holdFinish { await gate.passThrough() }
        return Data("not a real movie".utf8)
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}

final class EncoderGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    private var isOpen = false
    private var held = false
    private var misuse = 0

    let holdFinish: Bool

    init(holdFinish: Bool = false) {
        self.holdFinish = holdFinish
    }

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

@Test func framesCapturedBeforeADeleteAreNeverSavedAfterIt() async throws {
    let test = try VisualTestFolder()
    let source = FakeFrameSource()
    let gate = EncoderGate()
    let frames = holdingRecorder(test, source: source, gate: gate)
    try await frames.start()

    await source.send(squareFrame(x: 0, at: 1))
    try await waitUntil { gate.isHolding }
    await source.send(squareFrame(x: 100, at: 2))
    await frames.discardBuffered()
    gate.open()
    try await waitUntil { await frames.frameCounts().seen == 2 }
    await frames.stop()

    let saved = try test.context.database.video.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.isEmpty)
}

@Test func videoDeleteIgnoresWallClockChanges() async throws {
    let test = try VisualTestFolder()
    let gate = EncoderGate()
    gate.open()
    let frames = holdingRecorder(test, source: FakeFrameSource(), gate: gate)
    let queued = squareFrame(x: 0, at: 3_700)

    await frames.discardBuffered()
    await frames.handle(queued)
    await frames.handle(squareFrame(x: 100, at: -3_500))
    await frames.saveOpenSegments(endingAt: moment(-3_499))

    let saved = try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.capturedAt) == [moment(-3_500)])
}

@Test func aDeleteDuringRolloverRejectsThePendingFrame() async throws {
    let test = try VisualTestFolder()
    let gate = EncoderGate(holdFinish: true)
    defer { gate.open() }
    let frames = holdingRecorder(test, source: FakeFrameSource(), gate: gate)
    await frames.handle(squareFrame(x: 0, at: 0))
    let rollover = Task { await frames.handle(squareFrame(x: 100, at: 301)) }
    try await waitUntil { gate.isHolding }
    try #require(gate.isHolding)

    await frames.discardBuffered()
    gate.open()
    await rollover.value
    await frames.saveOpenSegments(endingAt: moment(302))

    #expect(try test.context.database.video.frameCount() == 0)
}

@Test func aDeleteWhileFinishingOneDisplayDiscardsAllDisplays() async throws {
    let test = try VisualTestFolder()
    let gate = EncoderGate(holdFinish: true)
    defer { gate.open() }
    let frames = holdingRecorder(test, source: FakeFrameSource(), gate: gate)
    await frames.handle(squareFrame(x: 0, at: 1, displayID: 1))
    await frames.handle(squareFrame(x: 100, at: 1, displayID: 2))
    try #require(await frames.frameCounts().kept == 2)

    let saving = Task { await frames.saveOpenSegments(endingAt: moment(2)) }
    try await waitUntil { gate.isHolding }
    try #require(gate.isHolding)
    await frames.discardBuffered()
    gate.open()
    await saving.value

    #expect(try test.context.database.video.frameCount() == 0)
}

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
