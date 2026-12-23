import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing
import os

@testable import RecallScreen

private actor HangingStopSource: FrameSource {
    private var holds = true
    private var held: [CheckedContinuation<Void, Never>] = []
    private var onStop: (@Sendable (String) -> Void)?
    private(set) var stops = 0

    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        self.onStop = onStop
    }

    func stop() async {
        stops += 1
        if holds { await withCheckedContinuation { held.append($0) } }
    }

    func interrupt() { onStop?("the displays changed") }

    func release() {
        holds = false
        held.forEach { $0.resume() }
        held = []
    }
}

private func openGate() -> EncoderGate {
    let gate = EncoderGate()
    gate.open()
    return gate
}

private func recorder(_ test: VisualTestFolder, _ source: any FrameSource) -> FrameRecorder {
    let gate = openGate()
    return FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: { width, height in HoldingEncoder(width: width, height: height, gate: gate) }
    )
}

@Test func aPauseDropsOpenVideoWhileClosingTheCaptureIsStuck() async throws {
    let test = try VisualTestFolder()
    let source = HangingStopSource()
    let frames = recorder(test, source)
    try await frames.start()
    await frames.handle(squareFrame(x: 0, at: 1))
    #expect(await frames.openSegments.count == 1)
    await source.interrupt()
    try await waitUntil { await source.stops == 1 }

    let pausing = Task { await frames.apply(RecordingState(paused: true)) }
    try await waitUntil { await frames.openSegments.isEmpty }
    #expect(await frames.openSegments.isEmpty)
    let resuming = Task { await frames.apply(RecordingState()) }
    await source.release()
    await pausing.value
    await resuming.value
    await frames.stop()

    #expect(try test.context.database.video.frameCount() == 0)
}

@Test func aSlowVideoSaveCannotComeBackAfterADelete() async throws {
    let test = try VisualTestFolder()
    let frames = recorder(test, FakeFrameSource())
    await frames.handle(squareFrame(x: 0, at: 1))
    let gate = DispatchSemaphore(value: 0)
    let saveQueue = await frames.saveQueue
    saveQueue.async { gate.wait() }
    let saving = Task { await frames.saveOpenSegments(endingAt: moment(2)) }
    try await waitUntil { await frames.saving != nil }
    #expect(await frames.saving != nil)

    let before = await frames.bufferDiscards
    let discarding = Task { await frames.discardBuffered() }
    try await waitUntil { await frames.bufferDiscards > before }
    _ = try test.context.database.deleteRecords(from: .distantPast, to: .distantFuture)
    gate.signal()
    await saving.value
    await discarding.value

    #expect(try test.context.database.video.frameCount() == 0)
    #expect(await frames.frameCounts().savesLeftAfterDelete == 0)
}

@Test func videoFromBeforeAPauseIsNotSavedOnceThePauseIsSaved() async throws {
    let test = try VisualTestFolder()
    let paused = OSAllocatedUnfairLock(initialState: false)
    let gate = openGate()
    let frames = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: { width, height in HoldingEncoder(width: width, height: height, gate: gate) },
        savedControl: { RecordingState(paused: paused.withLock { $0 }) }
    )
    await frames.handle(squareFrame(x: 0, at: 1))
    #expect(await frames.openSegments.count == 1)
    paused.withLock { $0 = true }
    await frames.saveOpenSegments(endingAt: moment(2))
    #expect(try test.context.database.video.frameCount() == 0)

    paused.withLock { $0 = false }
    await frames.handle(squareFrame(x: 40, at: 3))
    await frames.saveOpenSegments(endingAt: moment(4))
    #expect(try test.context.database.video.frameCount() > 0)
}

@Test(arguments: [false, true])
func aVideoThatReachesItsFullLengthDuringAPauseKeepsNothingFromThePause(
    resumesFirst: Bool
) async throws {
    let test = try VisualTestFolder()
    let paused = OSAllocatedUnfairLock(initialState: false)
    let gate = openGate()
    let frames = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 10,
        now: { moment(100) },
        makeEncoder: { width, height in HoldingEncoder(width: width, height: height, gate: gate) },
        isAway: { paused.withLock { $0 } },
        savedControl: { RecordingState(paused: paused.withLock { $0 }) }
    )
    await frames.handle(squareFrame(x: 0, at: 1))
    #expect(await frames.openSegments.count == 1)
    paused.withLock { $0 = true }
    await frames.handle(squareFrame(x: 20, at: 5))
    await frames.handle(squareFrame(x: 40, at: 12))
    if resumesFirst { paused.withLock { $0 = false } }
    await frames.handle(squareFrame(x: 60, at: 20))
    await frames.saveOpenSegments(endingAt: moment(21))

    let count = try test.context.database.video.frameCount()
    #expect(await frames.frameCounts().kept == (resumesFirst ? 2 : 1))
    #expect(await frames.frameCounts().droppedWhileAway == (resumesFirst ? 2 : 3))
    #expect(resumesFirst ? count > 0 : count == 0)
}

@Test func aFullVideoIsNotSavedWhenThePauseLandsAsItEnds() async throws {
    let test = try VisualTestFolder()
    let paused = OSAllocatedUnfairLock(initialState: false)
    let gate = openGate()
    let frames = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 10,
        now: { moment(100) },
        makeEncoder: { width, height in HoldingEncoder(width: width, height: height, gate: gate) },
        savedControl: { RecordingState(paused: paused.withLock { $0 }) }
    )
    await frames.handle(squareFrame(x: 0, at: 1))
    paused.withLock { $0 = true }
    await frames.handle(squareFrame(x: 40, at: 20))
    await frames.savesFinished()
    #expect(try test.context.database.video.frameCount() == 0)
}

@Test func videosFinishedBeforeAPauseAreKeptWhileTheirSavesWait() async throws {
    let test = try VisualTestFolder()
    let paused = OSAllocatedUnfairLock(initialState: false)
    let gate = openGate()
    let frames = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 10,
        now: { moment(100) },
        makeEncoder: { width, height in HoldingEncoder(width: width, height: height, gate: gate) },
        isAway: { paused.withLock { $0 } },
        savedControl: { RecordingState(paused: paused.withLock { $0 }) }
    )
    let hold = DispatchSemaphore(value: 0)
    let saveQueue = await frames.saveQueue
    saveQueue.async { hold.wait() }
    await frames.handle(squareFrame(x: 0, at: 1))
    await frames.handle(squareFrame(x: 40, at: 20))
    await frames.handle(squareFrame(x: 80, at: 40))
    #expect(await frames.frameCounts().kept == 3)

    paused.withLock { $0 = true }
    await frames.apply(RecordingState(paused: true))
    hold.signal()
    await frames.savesFinished()

    let saved = try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.capturedAt).sorted() == [moment(1), moment(20)])
}

@Test func aFinishedVideoWaitingToBeSavedOutlivesALowDiskAndAPause() async throws {
    let test = try VisualTestFolder()
    let gate = openGate()
    let frames = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 10,
        now: { moment(100) },
        makeEncoder: { width, height in HoldingEncoder(width: width, height: height, gate: gate) }
    )
    let hold = DispatchSemaphore(value: 0)
    let saveQueue = await frames.saveQueue
    saveQueue.async { hold.wait() }
    await frames.handle(squareFrame(x: 0, at: 1))
    await frames.handle(squareFrame(x: 40, at: 20))
    await frames.handle(squareFrame(x: 80, at: 40))
    await frames.holdAfterSave(.low)
    await frames.apply(RecordingState(paused: true))
    hold.signal()
    await frames.savesFinished()

    let saved = try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.capturedAt).sorted() == [moment(1), moment(20)])
}

@Test func aFullVideoBeingClosedWhenThePauseLandsIsKept() async throws {
    let test = try VisualTestFolder()
    let paused = OSAllocatedUnfairLock(initialState: false)
    let gate = EncoderGate(holdFinish: true)
    let source = FakeFrameSource()
    let frames = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 10,
        now: { moment(100) },
        makeEncoder: { width, height in HoldingEncoder(width: width, height: height, gate: gate) },
        isAway: { paused.withLock { $0 } },
        savedControl: { RecordingState(paused: paused.withLock { $0 }) }
    )
    try await frames.start()
    await source.send(squareFrame(x: 0, at: 1))
    await source.send(squareFrame(x: 40, at: 20))
    try await waitUntil { gate.isHolding }
    #expect(gate.isHolding)

    paused.withLock { $0 = true }
    let pausing = Task { await frames.apply(RecordingState(paused: true)) }
    try await waitUntil { await frames.statusLine() == "paused" }
    gate.open()
    await pausing.value
    await frames.savesFinished()
    await frames.stop()

    let saved = try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.capturedAt) == [moment(1)])
}
