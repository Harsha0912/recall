import CoreVideo
import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallScreen

private final class StuckEncoders: Sendable {
    enum Step { case append, finish, ready }

    private struct State {
        var stuckAt: Step?
        var given: [[TimeInterval]] = []
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(at step: Step?) { state = OSAllocatedUnfairLock(initialState: State(stuckAt: step)) }

    var made: Int { state.withLock { $0.given.count } }
    var given: [[TimeInterval]] { state.withLock { $0.given } }
    var waiting: Int { state.withLock { $0.waiting.count } }

    func work(at step: Step?) { state.withLock { $0.stuckAt = step } }

    func take(_ offset: TimeInterval, for encoder: Int) throws {
        try state.withLock { state in
            if state.stuckAt == .ready { throw EncoderTrouble.notReady }
            state.given[encoder].append(offset)
        }
    }

    func reach(_ step: Step) async {
        await withCheckedContinuation { waiting in
            let goesOn = state.withLock { state in
                guard state.stuckAt == step else { return true }
                state.waiting.append(waiting)
                return false
            }
            if goesOn { waiting.resume() }
        }
    }

    func answer() {
        let waiting = state.withLock { state in
            defer { state.waiting = [] }
            state.stuckAt = nil
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }

    func make() -> MakeVideoEncoder {
        { width, height in
            let number = self.state.withLock { state in
                state.given.append([])
                return state.given.count - 1
            }
            return StuckEncoder(width: width, height: height, number: number, encoders: self)
        }
    }
}

private final class StuckEncoder: VideoSegmentEncoder, Sendable {
    let width: Int
    let height: Int
    private let number: Int
    private let encoders: StuckEncoders

    init(width: Int, height: Int, number: Int, encoders: StuckEncoders) {
        self.width = width
        self.height = height
        self.number = number
        self.encoders = encoders
    }

    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool {
        try encoders.take(offset, for: number)
        await encoders.reach(.append)
        return true
    }

    func finish(at offset: TimeInterval) async throws -> Data {
        await encoders.reach(.finish)
        return Data("movie".utf8)
    }

    func cancel() {}
}

private final class StepClock: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: 0)
    private let start = SuspendingClock.now

    var now: SuspendingClock.Instant { start + .seconds(state.withLock { $0 }) }

    func move(to seconds: Int) { state.withLock { $0 = seconds } }
}

private struct StuckRig {
    let test: VisualTestFolder
    let source = FakeFrameSource()
    let window = FakeFrontWindow()
    let clock = StepClock()
    let log = OSAllocatedUnfairLock<[String]>(initialState: [])
    let encoders: StuckEncoders
    let recorder: FrameRecorder

    init(at step: StuckEncoders.Step?) throws {
        test = try VisualTestFolder()
        encoders = StuckEncoders(at: step)
        recorder = FrameRecorder(
            context: test.context,
            source: source,
            frontWindow: window,
            segmentDuration: 300,
            now: { moment(900) },
            makeEncoder: encoders.make(),
            encoderWait: EncoderWait(now: { [clock] in clock.now }),
            ledger: FrameLedger(write: { [log] line in log.withLock { $0.append(line) } }),
            earlySaveTiming: EarlySaveTiming(wait: { _ in })
        )
    }

    var encoderLines: [String] { log.withLock { $0.filter { $0.contains("video encoder") } } }

    func savedFrames() throws -> [Date] {
        try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
            .map(\.capturedAt)
    }

    func start() async throws {
        await recorder.apply(RecordingState())
        try await recorder.start()
    }

    func startWithAStuckSave() async throws {
        try await start()
        await source.send(squareFrame(x: 0, at: 0))
        await source.send(squareFrame(x: 100, at: 50))
        await source.send(squareFrame(x: 0, at: 400))
        try await waitUntil { encoders.waiting == 1 }
        try #require(encoders.waiting == 1)
    }

    func startWithAStuckEarlySave() async throws {
        try await start()
        await source.send(squareFrame(x: 0, at: 0))
        await source.send(squareFrame(x: 100, at: 50))
        try await waitUntil { await recorder.frameCounts().kept == 2 }
        _ = await recorder.saveBuffered(capturedIn: [moment(0)...moment(60)])
        try await waitUntil { encoders.waiting == 1 }
        try #require(encoders.waiting == 1)
    }

    func remove() {
        encoders.answer()
        try? FileManager.default.removeItem(at: test.folder)
    }
}

private let notAnswering =
    "stopped (the video encoder stopped answering, text in pictures isn't read either)"

@Test func aStuckSaveIsSaidAfterTwentySecondsAndLoggedOnce() async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckSave()

    rig.clock.move(to: 19)
    #expect(await rig.recorder.statusLine().hasPrefix("recording"))
    #expect(rig.encoderLines.isEmpty)
    rig.clock.move(to: 20)
    #expect(await rig.recorder.statusLine() == notAnswering)
    #expect(await rig.recorder.statusLine() == notAnswering)
    #expect(
        rig.encoderLines == ["video not saved, the video encoder hasn't answered for 20 s"]
    )

    rig.encoders.answer()
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    #expect(await rig.recorder.statusLine().hasPrefix("recording"))
    await rig.recorder.stop()
    #expect(try rig.savedFrames() == [moment(0), moment(50), moment(400)])
}

@Test func aStuckPictureIsSaidAndAPauseStillSaysPaused() async throws {
    let rig = try StuckRig(at: .append)
    defer { rig.remove() }
    try await rig.start()
    await rig.source.send(squareFrame(x: 0, at: 0))
    try await waitUntil { rig.encoders.waiting == 1 }
    rig.clock.move(to: 25)
    #expect(await rig.recorder.statusLine() == notAnswering)

    let recorder = rig.recorder
    let pausing = Task { await recorder.apply(RecordingState(paused: true)) }
    try await waitUntil { await recorder.state.paused }
    #expect(await recorder.statusLine() == "paused")
    rig.encoders.answer()
    await pausing.value
    await recorder.stop()
    #expect(try rig.savedFrames().isEmpty)
}

@Test func picturesTheEncoderRefusesForTwentySecondsAreSaid() async throws {
    let rig = try StuckRig(at: .ready)
    defer { rig.remove() }
    try await rig.start()
    for (index, second) in [0, 10, 20].enumerated() {
        #expect(await rig.recorder.statusLine().hasPrefix("recording"))
        rig.clock.move(to: second)
        await rig.source.send(squareFrame(x: index * 60, at: Double(second)))
        try await waitUntil { await rig.recorder.refusedPictures[1]?.last == rig.clock.now }
    }
    #expect(await rig.recorder.statusLine().hasPrefix("stopped (the video encoder took no more"))

    rig.encoders.work(at: nil)
    await rig.source.send(squareFrame(x: 200, at: 30))
    try await waitUntil { await rig.recorder.frameCounts().kept == 1 }
    #expect(await rig.recorder.statusLine().hasPrefix("recording"))
    await rig.recorder.stop()
}

@Test func aSingleRefusalOnAQuietScreenIsNoWarning() async throws {
    let rig = try StuckRig(at: .ready)
    defer { rig.remove() }
    try await rig.start()
    for (index, second) in [0, 30].enumerated() {
        rig.clock.move(to: second)
        await rig.source.send(squareFrame(x: index * 60, at: Double(second)))
        try await waitUntil { await rig.recorder.refusedPictures[1]?.last == rig.clock.now }
    }
    #expect(await rig.recorder.statusLine().hasPrefix("recording"))
    #expect(await !rig.recorder.statusLine().contains("last failure"))
    await rig.recorder.stop()
}

@Test func oneRefusingDisplayDoesNotSayThatAllVideoStopped() async throws {
    let rig = try StuckRig(at: nil)
    defer { rig.remove() }
    try await rig.start()
    await rig.source.send(squareFrame(x: 0, at: 0, displayID: 2))
    try await waitUntil { await rig.recorder.frameCounts().kept == 1 }
    rig.encoders.work(at: .ready)
    for (index, second) in [1, 11, 21].enumerated() {
        rig.clock.move(to: second)
        await rig.source.send(squareFrame(x: index * 60, at: Double(second)))
        try await waitUntil { await rig.recorder.refusedPictures[1]?.last == rig.clock.now }
    }
    let line = await rig.recorder.statusLine()
    #expect(line.hasPrefix("recording"))
    #expect(
        line.hasSuffix(
            "last failure: could not encode a frame: the video encoder took no more pictures"
        )
    )
    rig.encoders.work(at: nil)
    await rig.recorder.stop()
}

@Test func aStuckEarlySaveSaysOnlyThatSomeVideoIsMissing() async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckEarlySave()
    rig.clock.move(to: 20)
    let line = await rig.recorder.statusLine()
    #expect(line.hasPrefix("recording"))
    #expect(line.hasSuffix("last failure: could not save video: \(EncoderTrouble.notAnswering)"))

    await rig.source.send(squareFrame(x: 0, at: 60))
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    #expect(await rig.recorder.frameCounts().kept == 3)
    rig.encoders.answer()
    await rig.recorder.stop()
    #expect(try rig.savedFrames() == [moment(0), moment(50), moment(60)])
}
