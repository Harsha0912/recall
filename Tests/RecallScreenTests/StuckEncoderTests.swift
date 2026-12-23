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
    private let state = OSAllocatedUnfairLock(initialState: (time: 0, ends: [Int]()))
    private let start = SuspendingClock.now

    var now: SuspendingClock.Instant { start + .seconds(state.withLock { $0.time }) }

    func move(to seconds: Int) { state.withLock { $0.time = seconds } }

    func isWaited(until seconds: Int, times: Int = 1) -> Bool {
        state.withLock { $0.ends.filter { $0 == seconds }.count >= times }
    }

    func sleep(_ limit: Duration) async throws {
        let end = state.withLock { state in
            let end = state.time + Int(limit.components.seconds)
            state.ends.append(end)
            return end
        }
        while state.withLock({ $0.time }) < end { try await Task.sleep(for: .milliseconds(5)) }
    }
}

private struct StuckRig {
    let test: VisualTestFolder
    let source = FakeFrameSource()
    let window = FakeFrontWindow()
    let clock = StepClock()
    let wall = OSAllocatedUnfairLock(initialState: moment(900))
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
            now: { [wall] in wall.withLock { $0 } },
            makeEncoder: encoders.make(),
            encoderWait: EncoderWait(
                now: { [clock] in clock.now },
                sleep: { [clock] in try await clock.sleep($0) }
            ),
            ledger: FrameLedger(write: { [log] line in log.withLock { $0.append(line) } }),
            isAway: { [list = test.context.exclusions] in list.isChanging },
            earlySaveTiming: EarlySaveTiming(wait: { _ in }),
            videoSpace: VideoSpace(interval: .seconds(3_600))
        )
    }

    var stuck: Int {
        get async { await recorder.encoderCalls.values.filter(\.isGivenUp).count }
    }

    var encoderLines: [String] { log.withLock { $0.filter { $0.contains("video encoder") } } }

    func savedEnds() throws -> [Date] {
        try test.context.database.video.segments(from: .distantPast, to: .distantFuture)
            .map(\.endedAt)
    }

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
        try await waitUntil { encoders.waiting == 1 && clock.isWaited(until: 60, times: 3) }
        try #require(encoders.waiting == 1 && clock.isWaited(until: 60, times: 3))
    }

    func pauseThenResume(whenClosed: Bool = false) async throws -> Task<Void, Never> {
        let recorder = recorder
        let pausing = Task { await recorder.apply(RecordingState(paused: true)) }
        try await waitUntil { await recorder.state.paused }
        if whenClosed {
            try await waitUntil { await source.stopCount == 1 }
            try #require(await source.stopCount == 1)
        }
        let resuming = Task { await recorder.apply(RecordingState()) }
        try await waitUntil { await !recorder.state.paused }
        return Task {
            await pausing.value
            await resuming.value
        }
    }

    func startWithAStuckEarlySave() async throws {
        try await start()
        await source.send(squareFrame(x: 0, at: 0))
        await source.send(squareFrame(x: 100, at: 50))
        try await waitUntil { await recorder.frameCounts().kept == 2 }
        _ = await recorder.saveBuffered(capturedIn: [moment(0)...moment(60)])
        try await waitUntil {
            encoders.waiting == 1 && clock.isWaited(until: 60, times: 3)
        }
        try #require(encoders.waiting == 1 && clock.isWaited(until: 60, times: 3))
    }

    func remove() {
        encoders.answer()
        try? FileManager.default.removeItem(at: test.folder)
    }
}

private let notAnswering =
    "stopped (the video encoder stopped answering, text in pictures isn't read either), "
    + "trying again in "
private let givenUp = "video given up, the video encoder didn't answer, about 400 s lost"

@Test func aStuckSaveIsSaidAfterTwentySecondsAndLoggedOnce() async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckSave()

    rig.clock.move(to: 19)
    #expect(await rig.recorder.statusLine().hasPrefix("recording"))
    #expect(rig.encoderLines.isEmpty)
    rig.clock.move(to: 20)
    #expect(await rig.recorder.statusLine() == notAnswering + "40 s")
    #expect(await rig.recorder.statusLine() == notAnswering + "40 s")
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
    #expect(await rig.recorder.statusLine() == notAnswering + "35 s")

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

@Test func aSaveThatAnswersJustInTimeIsKeptWhole() async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckSave()
    rig.clock.move(to: 59)
    try await Task.sleep(for: .milliseconds(50))
    rig.encoders.answer()
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    await rig.recorder.stop()

    #expect(try rig.savedFrames() == [moment(0), moment(50), moment(400)])
    #expect(!rig.encoderLines.contains(givenUp))
}

@Test func aStuckSaveIsGivenUpAfterAMinuteAndTheDisplayRecordsOn() async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckSave()
    rig.clock.move(to: 60)
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }

    #expect(await rig.recorder.frameCounts().kept == 3)
    #expect(rig.encoderLines == [givenUp])
    #expect(await rig.recorder.statusLine().hasPrefix("recording"))
    #expect(
        await rig.recorder.statusLine().hasSuffix(
            "last failure: could not save video: the video encoder stopped answering, "
                + "recording again"
        )
    )

    rig.encoders.answer()
    try await waitUntil { await rig.stuck == 0 }
    await rig.recorder.stop()
    #expect(await rig.stuck == 0)
    #expect(try rig.savedFrames() == [moment(400)])
    #expect(await rig.recorder.problemLine() == nil)
}

@Test func aStuckPictureIsGivenUpAndTheDisplayRecordsOn() async throws {
    let rig = try StuckRig(at: nil)
    defer { rig.remove() }
    try await rig.start()
    await rig.source.send(squareFrame(x: 0, at: 0))
    try await waitUntil { await rig.recorder.frameCounts().kept == 1 }
    try await waitUntil { rig.clock.isWaited(until: 60) }
    rig.clock.move(to: 100)
    rig.encoders.work(at: .append)
    let stuck = squareFrame(x: 100, at: 70)
    let missed = try #require(await rig.source.settings?.missed)
    missed.changed(on: 1, at: stuck.heldAt)
    missed.released([stuck])
    let later = stuck.heldAt + .seconds(5)
    #expect(!missed.isDue(on: 1, at: later))
    await rig.source.send(stuck)
    try await waitUntil { rig.encoders.waiting == 1 && rig.clock.isWaited(until: 160) }
    try #require(rig.encoders.waiting == 1 && rig.clock.isWaited(until: 160))
    rig.clock.move(to: 160)
    try await waitUntil { await rig.stuck == 1 }
    try await waitUntil(within: 10) { missed.isDue(on: 1, at: later) }
    #expect(missed.isDue(on: 1, at: later))
    rig.encoders.work(at: nil)
    await rig.source.send(squareFrame(x: 100, at: 80))
    try await waitUntil { await rig.recorder.frameCounts().kept == 2 }
    rig.encoders.answer()
    try await waitUntil { await rig.stuck == 0 }
    await rig.recorder.stop()

    #expect(try rig.savedFrames() == [moment(80)])
}

@Test func threeStuckEncodersStopNewVideoUntilOneAnswers() async throws {
    let rig = try StuckRig(at: .append)
    defer { rig.remove() }
    try await rig.start()
    for turn in 1...3 {
        await rig.source.send(squareFrame(x: turn * 50, at: Double(turn * 10)))
        try await waitUntil { rig.clock.isWaited(until: turn * 60) }
        try await waitUntil { rig.encoders.waiting == turn }
        try #require(rig.clock.isWaited(until: turn * 60) && rig.encoders.waiting == turn)
        rig.clock.move(to: turn * 60)
        try await waitUntil { await rig.stuck == turn }
    }
    await rig.source.send(squareFrame(x: 10, at: 40))
    try await waitUntil { await rig.recorder.frameCounts().seen == 4 }
    #expect(rig.encoders.made == 3)
    #expect(
        await rig.recorder.statusLine().hasPrefix(
            "stopped (the video encoder stopped answering too often, reopen Recall"
        )
    )

    rig.encoders.answer()
    try await waitUntil { await rig.stuck == 0 }
    await rig.source.send(squareFrame(x: 220, at: 50))
    try await waitUntil { await rig.recorder.frameCounts().kept == 1 }
    await rig.recorder.stop()
    #expect(try rig.savedFrames() == [moment(50)])
}

@Test(arguments: [false, true])
func aLateAnswerAfterADeleteBringsNothingBack(givenUpFirst: Bool) async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckSave()
    if givenUpFirst {
        rig.clock.move(to: 60)
        try await waitUntil { await rig.stuck == 1 }
        try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    }
    await rig.recorder.discardBuffered()
    rig.encoders.answer()
    try await waitUntil { await rig.recorder.encoderCalls.isEmpty }
    await rig.recorder.stop()

    #expect(try rig.savedFrames().isEmpty)
    #expect(rig.encoderLines.contains(givenUp) == givenUpFirst)
}

@Test func aDeletedVideoThatNeverAnswersIsNotCalledLost() async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckSave()
    await rig.recorder.discardBuffered()
    rig.clock.move(to: 60)
    try await waitUntil { await rig.stuck == 1 }
    await rig.recorder.stop()

    #expect(!rig.encoderLines.contains(givenUp))
    #expect(try rig.savedFrames().isEmpty)
}

@Test(arguments: [false, true])
func anAnswerAfterAPauseKeepsOnlyWhatWasSavedBefore(resumes: Bool) async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckSave()
    await rig.source.send(squareFrame(x: 200, at: 410))
    await rig.source.send(squareFrame(x: 0, at: 420))
    let recorder = rig.recorder
    let changing: Task<Void, Never>
    if resumes {
        changing = try await rig.pauseThenResume()
    } else {
        changing = Task { await recorder.apply(RecordingState(paused: true)) }
        try await waitUntil { await recorder.state.paused }
    }
    rig.encoders.answer()
    await changing.value
    await recorder.stop()

    try await waitUntil { (try? rig.savedFrames().isEmpty) == false }
    #expect(try rig.savedFrames() == [moment(0), moment(50)])
    if resumes { #expect(rig.encoders.given == [[0, 50]]) }
}

@Test func aVideoGivenUpBeforeAPauseStaysGone() async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckSave()
    rig.clock.move(to: 60)
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    await rig.recorder.apply(RecordingState(paused: true))
    rig.encoders.answer()
    try await waitUntil { await rig.stuck == 0 }
    await rig.recorder.stop()

    #expect(try rig.savedFrames().isEmpty)
}

@Test func aPauseEndsWithoutAnAnswerAndResumeRecordsAgain() async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckSave()
    let changing = try await rig.pauseThenResume(whenClosed: true)
    rig.clock.move(to: 60)
    await changing.value
    try await waitUntil { await rig.source.startCount == 2 }
    #expect(await rig.source.startCount == 2)

    await rig.source.send(squareFrame(x: 40, at: 500))
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    rig.encoders.answer()
    await rig.recorder.stop()
    #expect(try rig.savedFrames() == [moment(500)])
}

@Test func noPictureFromBeforeAPauseIsStretchedOverIt() async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckSave()
    await rig.source.send(squareFrame(x: 200, at: 410))
    var steady = RecordingState()
    steady.visualTrial = VisualTrial(steadySampling: true)
    let recorder = rig.recorder
    let switching = Task { [steady] in await recorder.apply(steady) }
    try await waitUntil { await rig.source.stopCount == 1 }
    try #require(await rig.source.stopCount == 1)
    let changing = try await rig.pauseThenResume()
    rig.encoders.answer()
    await switching.value
    await changing.value
    await recorder.stop()

    #expect(try rig.savedFrames() == [moment(0), moment(50)])
    #expect(rig.encoders.made == 1)
}

@Test(arguments: [false, true], [false, true])
func aVideoOpenAtALockEndsAtTheLock(unlocksFirst: Bool, answers: Bool) async throws {
    let rig = try StuckRig(at: nil)
    defer { rig.remove() }
    try await rig.start()
    await rig.source.send(squareFrame(x: 0, at: 390, displayID: 2))
    try await waitUntil { await rig.recorder.frameCounts().kept == 1 }
    rig.encoders.work(at: .finish)
    await rig.source.send(squareFrame(x: 0, at: 0))
    await rig.source.send(squareFrame(x: 100, at: 400))
    try await waitUntil { rig.encoders.waiting == 1 && rig.clock.isWaited(until: 60, times: 3) }
    try #require(rig.encoders.waiting == 1 && rig.clock.isWaited(until: 60, times: 3))

    rig.wall.withLock { $0 = moment(410) }
    var locked = RecordingState()
    locked.isAway = true
    let recorder = rig.recorder
    let locking = Task { [locked] in await recorder.apply(locked) }
    try await waitUntil { await rig.source.stopCount == 1 }
    try #require(await rig.source.stopCount == 1)
    rig.wall.withLock { $0 = moment(30_000) }
    let unlocking = unlocksFirst ? Task { await recorder.apply(RecordingState()) } : nil
    if unlocksFirst { try await waitUntil { await !recorder.state.isAway } }
    if answers {
        rig.encoders.answer()
    } else {
        rig.encoders.work(at: nil)
        rig.clock.move(to: 60)
    }
    await locking.value
    await unlocking?.value
    await recorder.stop()

    #expect(try rig.savedEnds().allSatisfy { $0 <= moment(410) })
    let kept = [moment(390), moment(400)]
    #expect(try rig.savedFrames().sorted() == (answers ? [moment(0)] : []) + kept)
}

@Test func aStuckEarlySaveIsGivenUpAndRecordingNeverStops() async throws {
    let rig = try StuckRig(at: .finish)
    defer { rig.remove() }
    try await rig.startWithAStuckEarlySave()
    await rig.source.send(squareFrame(x: 0, at: 60))
    try await waitUntil { await rig.recorder.frameCounts().kept == 3 }
    rig.clock.move(to: 60)
    try await waitUntil { await rig.stuck == 1 }
    try await waitUntil(within: 10) {
        await rig.recorder.statusLine().hasSuffix("\(EncoderTrouble.recovered)")
    }
    #expect(await rig.recorder.statusLine().hasSuffix("\(EncoderTrouble.recovered)"))
    #expect(await rig.recorder.statusLine().hasPrefix("recording"))
    rig.encoders.answer()
    try await waitUntil { await rig.stuck == 0 }
    await rig.recorder.stop()
    #expect(try rig.savedFrames() == [moment(60)])
}

@Test func anEarlySaveWithAStuckPictureEndsAfterADelete() async throws {
    let rig = try StuckRig(at: nil)
    defer { rig.remove() }
    try await rig.start()
    await rig.source.send(squareFrame(x: 0, at: 0))
    try await waitUntil { await rig.recorder.frameCounts().kept == 1 }
    try await waitUntil { rig.clock.isWaited(until: 60) }
    rig.clock.move(to: 100)
    rig.encoders.work(at: .append)
    await rig.source.send(squareFrame(x: 100, at: 50))
    try await waitUntil { rig.encoders.waiting == 1 && rig.clock.isWaited(until: 160) }
    let save = await rig.recorder.saveBuffered(capturedIn: [moment(0)...moment(60)])
    await rig.recorder.discardBuffered()
    let ended = OSAllocatedUnfairLock(initialState: false)
    Task {
        await save?.value
        ended.withLock { $0 = true }
    }
    try await waitUntil(within: 10) { ended.withLock { $0 } }
    #expect(ended.withLock { $0 })
    #expect(rig.encoders.waiting == 1)

    rig.clock.move(to: 160)
    try await waitUntil { await rig.stuck == 1 }
    #expect(await rig.recorder.problemLine() == nil)
    #expect(!rig.encoderLines.contains { $0.contains("given up") })
    rig.encoders.answer()
    await rig.recorder.stop()
    #expect(try rig.savedFrames().isEmpty)
}

@Test func aListChangedTwiceBehindAStuckEncoderEndsWithTheNewestList() async throws {
    let rig = try StuckRig(at: .append)
    let (recorder, list) = (rig.recorder, rig.test.context.exclusions)
    try await rig.start()
    await rig.source.send(squareFrame(x: 0, at: 0))
    try await waitUntil { rig.encoders.waiting == 1 }
    await rig.source.send(squareFrame(x: 100, at: 2))

    list.beginChange()
    list.replace(bundleIDs: ["com.example.One"], hosts: [])
    let first = Task { await recorder.apply(RecordingState()) }
    try await waitUntil { await rig.source.stopCount == 1 }
    list.beginChange()
    list.replace(bundleIDs: ["com.example.Two"], hosts: [])
    let second = Task { await recorder.apply(RecordingState()) }
    #expect(await rig.source.startCount == 1)
    rig.encoders.answer()
    await first.value
    await second.value
    list.endChange()
    list.endChange()

    #expect(await rig.source.startCount == 2)
    #expect(await rig.source.settings?.exclusions.bundleIDs == ["com.example.Two"])
    await rig.source.send(squareFrame(x: 200, at: 60))
    try await waitUntil { await recorder.frameCounts().kept == 2 }
    await recorder.stop()
    #expect(try rig.savedFrames() == [moment(0), moment(60)])
}
