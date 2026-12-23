import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallScreen

private final class StepClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval

    init(_ seconds: TimeInterval) {
        self.seconds = seconds
    }

    var now: Date { lock.withLock { moment(seconds) } }

    func set(_ value: TimeInterval) {
        lock.withLock { seconds = value }
    }
}

private let recent = [moment(-1)...moment(600)]

private func recorder(_ test: VisualTestFolder, clock: StepClock) -> FrameRecorder {
    FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { clock.now },
        makeEncoder: makeHEVCEncoder,
        earlySaveTiming: EarlySaveTiming(
            holdChecks: [20, 40],
            wait: { try? await Task.sleep(for: .seconds($0 * 3_600)) }
        )
    )
}

private func savedTimes(_ test: VisualTestFolder) throws -> [Date] {
    try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
        .map(\.capturedAt)
}

private func savedStarts(_ test: VisualTestFolder) throws -> [Date] {
    try test.context.database.video.segments(from: .distantPast, to: .distantFuture)
        .map(\.startedAt)
}

private func moving(_ second: Double) -> ScreenFrame {
    squareFrame(x: Int(second) % 2 == 0 ? 0 : 150, at: second)
}

@Test func anAskInsideTheGapIsToldWhenTheGapEndsAndWhatIsStillWanted() async throws {
    let test = try VisualTestFolder()
    let clock = StepClock(10)
    let frames = recorder(test, clock: clock)
    try await frames.start()
    await frames.handle(moving(0))
    await frames.handle(moving(3))

    let first = await frames.askToSaveBuffered(capturedIn: recent)
    let save = try #require(first.save)
    #expect(first.retry == nil)
    await save.value
    #expect(try savedTimes(test) == [moment(0), moment(3)])

    let same = await frames.askToSaveBuffered(capturedIn: recent)
    #expect(same.save == save)
    #expect(same.retry == nil)

    clock.set(15)
    await frames.handle(moving(12))
    await frames.handle(moving(13))
    let turned = await frames.askToSaveBuffered(capturedIn: recent)
    #expect(turned.save == save)
    #expect(turned.retry == EarlySaveRetry(at: moment(20), ranges: [moment(-1)...moment(15)]))
    #expect(try savedTimes(test).count == 2)
    await frames.stop()
}

@Test func theRetrySavesTheTurnedAwayFramesOnceAndLosesNoFrame() async throws {
    let test = try VisualTestFolder()
    let clock = StepClock(10)
    let frames = recorder(test, clock: clock)
    try await frames.start()
    await frames.handle(moving(0))
    await frames.handle(moving(3))
    await (await frames.askToSaveBuffered(capturedIn: recent)).save?.value

    clock.set(15)
    await frames.handle(moving(12))
    await frames.handle(moving(13))
    let retry = try #require(await frames.askToSaveBuffered(capturedIn: recent).retry)

    clock.set(17)
    await frames.handle(moving(16))
    clock.set(19.9)
    #expect(await frames.askToSaveBuffered(capturedIn: retry.ranges).retry != nil)
    #expect(try savedTimes(test).count == 2)

    clock.set(20)
    let answer = await frames.askToSaveBuffered(capturedIn: retry.ranges)
    #expect(answer.retry == nil)
    try await #require(answer.save).value
    #expect(try savedTimes(test) == [0, 3, 12, 13, 16].map { moment($0) })
    #expect(await frames.askToSaveBuffered(capturedIn: retry.ranges).save == answer.save)

    clock.set(26)
    await frames.handle(moving(25))
    await frames.stop()

    #expect(try savedTimes(test) == [0, 3, 12, 13, 16, 25].map { moment($0) })
    #expect(try savedStarts(test) == [0, 12, 25].map { moment($0) })
    let counts = await frames.frameCounts()
    #expect(counts.kept == 6)
    #expect(counts.segmentsSaved == 3)
}

@Test func nothingIsOfferedForRetryWhilePausedOrWhenNothingNewIsAsked() async throws {
    let test = try VisualTestFolder()
    let clock = StepClock(10)
    let frames = recorder(test, clock: clock)
    try await frames.start()
    await frames.handle(moving(0))
    await (await frames.askToSaveBuffered(capturedIn: recent)).save?.value

    clock.set(14)
    let older = [moment(-1)...moment(5)]
    #expect(await frames.askToSaveBuffered(capturedIn: older).retry == nil)

    await frames.handle(moving(13))
    await frames.apply(RecordingState(paused: true))
    #expect(await frames.askToSaveBuffered(capturedIn: recent).retry == nil)
    await frames.stop()
    #expect(try savedTimes(test) == [moment(0)])
}

private final class HoldGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [UUID: (seconds: TimeInterval, resume: CheckedContinuation<Void, Never>)] =
        [:]
    private var cancelled: Set<UUID> = []

    var asked: [TimeInterval] { lock.withLock { waiting.values.map(\.seconds).sorted() } }

    func wait(_ seconds: TimeInterval) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let gone = lock.withLock { () -> Bool in
                    if cancelled.contains(id) { return true }
                    waiting[id] = (seconds, continuation)
                    return false
                }
                if gone { continuation.resume() }
            }
        } onCancel: {
            let held = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                cancelled.insert(id)
                return waiting.removeValue(forKey: id)?.resume
            }
            held?.resume()
        }
    }

    func release() {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { waiting = [:] }
            return waiting.values.map(\.resume)
        }
        for continuation in ready {
            continuation.resume()
        }
    }
}

@Test func aLaterCutStillWatchesTheEarlierAsksFramesThatArriveLate() async throws {
    let test = try VisualTestFolder()
    let clock = StepClock(10)
    let gate = HoldGate()
    let frames = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { clock.now },
        makeEncoder: makeHEVCEncoder,
        earlySaveTiming: EarlySaveTiming(
            holdChecks: [2, 5, HeldFrames.longestHold],
            wait: { await gate.wait($0) }
        )
    )
    try await frames.start()
    await frames.handle(moving(0))
    await frames.handle(moving(3))
    await (await frames.askToSaveBuffered(capturedIn: recent)).save?.value
    try await waitUntil { gate.asked == [2] }

    clock.set(19.5)
    await frames.handle(moving(8))
    clock.set(20)
    let later = await frames.askToSaveBuffered(capturedIn: [moment(11)...moment(600)])
    #expect(later.save == nil)
    #expect(later.retry == nil)
    try await waitUntil { gate.asked == [2] }
    #expect(try savedTimes(test) == [moment(0), moment(3)])

    gate.release()
    try await waitUntil { (try? savedTimes(test).count) == 3 }
    #expect(try savedTimes(test) == [0, 3, 8].map { moment($0) })
    await frames.stop()
    #expect(try savedTimes(test) == [0, 3, 8].map { moment($0) })
}

@Test func anAskForHeldFramesTheCurrentCutDoesNotWatchIsOfferedARetry() async throws {
    let test = try VisualTestFolder()
    let clock = StepClock(10)
    let frames = recorder(test, clock: clock)
    try await frames.start()
    await frames.handle(moving(6))
    await (await frames.askToSaveBuffered(capturedIn: [moment(5)...moment(600)])).save?.value
    #expect(try savedTimes(test) == [moment(6)])

    clock.set(14)
    let watched = await frames.askToSaveBuffered(capturedIn: [moment(6)...moment(9)])
    #expect(watched.retry == nil)
    let unwatched = await frames.askToSaveBuffered(capturedIn: [moment(1)...moment(4.5)])
    #expect(unwatched.retry == EarlySaveRetry(at: moment(20), ranges: [moment(1)...moment(4.5)]))
    await frames.stop()
}
