import CoreVideo
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallScreen

private final class TestClock: @unchecked Sendable {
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

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set(_ next: Bool) {
        lock.withLock { value = next }
    }
}

private final class WaitGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [UUID: (seconds: TimeInterval, resume: CheckedContinuation<Void, Never>)] =
        [:]
    private var cancelled: Set<UUID> = []

    var asked: [TimeInterval] { lock.withLock { waiting.values.map(\.seconds).sorted() } }

    func wait(_ seconds: TimeInterval) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let alreadyCancelled = lock.withLock { () -> Bool in
                    if cancelled.contains(id) { return true }
                    waiting[id] = (seconds, continuation)
                    return false
                }
                if alreadyCancelled { continuation.resume() }
            }
        } onCancel: {
            let held = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                cancelled.insert(id)
                return waiting.removeValue(forKey: id)?.resume
            }
            held?.resume()
        }
    }

    func release(_ matches: (TimeInterval) -> Bool = { _ in true }) {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            let ids = waiting.filter { matches($0.value.seconds) }.map(\.key)
            return ids.compactMap { waiting.removeValue(forKey: $0)?.resume }
        }
        for continuation in ready {
            continuation.resume()
        }
    }
}

private final class EncoderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var held: CheckedContinuation<Void, Never>?
    private var appends = 0
    private var appending = false
    private var finished = 0
    private var overlapped = false

    var isHolding: Bool { lock.withLock { held != nil } }
    var finishes: Int { lock.withLock { finished } }
    var finishedWhileAppending: Bool { lock.withLock { overlapped } }

    func append() async {
        let second = lock.withLock { () -> Bool in
            appends += 1
            appending = true
            return appends == 2
        }
        if second {
            await withCheckedContinuation { continuation in
                lock.withLock { held = continuation }
            }
        }
        lock.withLock { appending = false }
    }

    func finish() {
        lock.withLock {
            finished += 1
            if appending { overlapped = true }
        }
    }

    func letGo() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { held = nil }
            return held
        }
        continuation?.resume()
    }
}

private final class SlowAppendEncoder: VideoSegmentEncoder, @unchecked Sendable {
    let width: Int
    let height: Int
    private let log: EncoderLog

    init(width: Int, height: Int, log: EncoderLog) {
        self.width = width
        self.height = height
        self.log = log
    }

    func append(_ pixelBuffer: CVPixelBuffer, at offset: TimeInterval) async throws -> Bool {
        await log.append()
        return true
    }

    func finish(at offset: TimeInterval) async throws -> Data {
        log.finish()
        return Data("not a real movie".utf8)
    }

    func cancel() {}
}

private let settle = EarlySaveTiming().settle
private let recent = [moment(-1)...moment(600)]

private func isSettle(_ seconds: TimeInterval) -> Bool { seconds <= settle }

private func recorder(
    _ test: VisualTestFolder,
    clock: TestClock,
    gate: WaitGate,
    isAway: @escaping @Sendable () -> Bool = { false }
) -> FrameRecorder {
    FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { clock.now },
        makeEncoder: makeHEVCEncoder,
        isAway: isAway,
        earlySaveTiming: EarlySaveTiming(holdChecks: [20, 40], wait: { await gate.wait($0) })
    )
}

private func savedFrames(_ test: VisualTestFolder) throws -> [FrameRecord] {
    try test.context.database.video.frames(from: .distantPast, to: .distantFuture)
}

private func savedSegments(_ test: VisualTestFolder) throws -> [VideoSegment] {
    try test.context.database.video.segments(from: .distantPast, to: .distantFuture)
}

private func movingFrame(_ second: Double) -> ScreenFrame {
    squareFrame(x: Int(second) % 2 == 0 ? 0 : 150, at: second)
}

@Test func aStillScreenIsSavedEncryptedWhenAskedAndThenWritesNothingMore() async throws {
    let test = try VisualTestFolder()
    try test.context.database.moments.insert(
        Moment(
            timestamp: moment(1),
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Plan",
            text: "plan",
            source: .accessibility
        )
    )
    let clock = TestClock(60)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    let still = squareFrame(x: 0, at: 0)
    await frames.handle(still)

    let save = try #require(await frames.saveBuffered(capturedIn: recent))
    await save.value

    let segment = try #require(try savedSegments(test).first)
    #expect(segment.startedAt == moment(0))
    #expect(segment.endedAt > moment(0))
    #expect(segment.endedAt < moment(60))
    let frame = try #require(try savedFrames(test).first)
    #expect(frame.capturedAt == moment(0))
    let rowID = try test.context.database.moments.rowID(atOrBefore: moment(1))
    #expect(rowID != nil)
    #expect(frame.momentRowID == rowID)
    let raw = try Data(contentsOf: test.folder.appendingPathComponent(segment.file))
    #expect(raw.range(of: Data("ftyp".utf8)) == nil)
    #expect(try test.files().read(segment.file).range(of: Data("ftyp".utf8)) != nil)

    for second in 61...660 {
        clock.set(Double(second))
        await frames.handle(
            ScreenFrame(
                pixelBuffer: still.pixelBuffer,
                capturedAt: moment(Double(second)),
                displayID: still.displayID
            )
        )
    }
    await frames.stop()

    let counts = await frames.frameCounts()
    #expect(counts.kept == 1)
    #expect(counts.segmentsSaved == 1)
    #expect(try savedFrames(test).count == 1)
}

@Test func anActiveScreenKeepsRecordingAndTheTwoSegmentsMeet() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(7)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    for second in [0.0, 3, 6] {
        await frames.handle(movingFrame(second))
    }

    let save = try #require(await frames.saveBuffered(capturedIn: recent))
    try await waitUntil { gate.asked.contains(where: isSettle) }
    #expect(try savedFrames(test).isEmpty)

    clock.set(14)
    await frames.handle(movingFrame(13))
    gate.release(isSettle)
    await save.value
    #expect(try savedFrames(test).map(\.capturedAt) == [moment(0), moment(3), moment(6)])

    clock.set(17)
    await frames.handle(movingFrame(16))
    await frames.stop()

    let segments = try savedSegments(test)
    #expect(segments.map(\.startedAt) == [moment(0), moment(13)])
    #expect(segments.first?.endedAt == moment(13))
    #expect(try savedFrames(test).map(\.capturedAt) == [0, 3, 6, 13, 16].map { moment($0) })
    #expect(await frames.frameCounts().kept == 5)
}

@Test func framesThatClearTheHoldLaterAreSavedOnceWithoutNewerOnes() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(10)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(movingFrame(0))
    await frames.handle(movingFrame(3))

    let save = try #require(await frames.saveBuffered(capturedIn: recent))
    await save.value
    #expect(try savedFrames(test).count == 2)

    await frames.handle(movingFrame(6))
    await frames.handle(movingFrame(9))
    #expect(try savedFrames(test).count == 2)

    clock.set(13)
    await frames.handle(movingFrame(12))
    try await waitUntil { (try? savedFrames(test).count) == 4 }
    #expect(try savedFrames(test).map(\.capturedAt) == [0, 3, 6, 9].map { moment($0) })
    #expect(try savedSegments(test).last?.endedAt == moment(12))

    clock.set(16)
    await frames.handle(movingFrame(15))
    gate.release()
    try await Task.sleep(for: .milliseconds(100))
    #expect(try savedFrames(test).count == 4)
    #expect(await frames.frameCounts().segmentsSaved == 2)

    await frames.stop()
    #expect(try savedFrames(test).count == 6)
    #expect(try savedSegments(test).count == 3)
}

@Test func aStillScreenBehindTheHoldIsSavedWhenTheHoldWindowEnds() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(10)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()

    #expect(await frames.saveBuffered(capturedIn: recent) == nil)
    await frames.handle(movingFrame(6))
    #expect(try savedFrames(test).isEmpty)

    clock.set(20)
    try await waitUntil { gate.asked.contains { !isSettle($0) } }
    gate.release { !isSettle($0) }
    try await waitUntil { (try? savedFrames(test).count) == 1 }
    #expect(try savedFrames(test).map(\.capturedAt) == [moment(6)])

    clock.set(40)
    await frames.handle(movingFrame(25))
    try await Task.sleep(for: .milliseconds(100))
    #expect(try savedFrames(test).count == 1)
    await frames.stop()
}

@Test func aStillScreenIsSavedOnceItsVideoIsFiveMinutesLong() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(1)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    let still = squareFrame(x: 0, at: 0)
    await frames.handle(still)

    clock.set(309)
    await frames.checkVideoSpace()
    #expect(await frames.settling.isEmpty)
    #expect(await frames.openSegments.count == 1)

    clock.set(310)
    await frames.checkVideoSpace()
    #expect(await frames.openSegments.isEmpty)
    try await waitUntil { (try? savedSegments(test).count) == 1 }
    let segment = try #require(try savedSegments(test).first)
    #expect(segment.startedAt == moment(0))
    #expect(segment.endedAt == moment(300))

    clock.set(1_000)
    await frames.checkVideoSpace()
    await frames.handle(
        ScreenFrame(
            pixelBuffer: still.pixelBuffer,
            capturedAt: moment(1_000),
            displayID: still.displayID
        )
    )
    #expect(await frames.openSegments.isEmpty)
    await frames.handle(squareFrame(x: 150, at: 1_001))
    clock.set(1_002)
    await frames.stop()
    #expect(try savedFrames(test).map(\.capturedAt) == [moment(0), moment(1_001)])
    #expect(try savedSegments(test).count == 2)
}

@Test func aPauseAfterFiveStillMinutesKeepsTheSavedVideo() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(1)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(squareFrame(x: 0, at: 0))
    await frames.handle(squareFrame(x: 0, at: 200, displayID: 2))
    clock.set(320)
    await frames.checkVideoSpace()
    try await waitUntil { (try? savedSegments(test).count) == 1 }
    #expect(await Array(frames.openSegments.keys) == [2])

    await frames.apply(RecordingState(paused: true))
    #expect(try savedFrames(test).map(\.capturedAt) == [moment(0)])
    await frames.stop()
}

@Test func aStillScreenIsNotSavedWhileAway() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(1)
    let gate = WaitGate()
    let away = Flag()
    let frames = recorder(test, clock: clock, gate: gate, isAway: { away.isSet })
    try await frames.start()
    await frames.handle(squareFrame(x: 0, at: 0))
    away.set(true)
    clock.set(400)
    await frames.checkVideoSpace()
    #expect(await frames.openSegments.count == 1)
    #expect(try savedSegments(test).isEmpty)
    away.set(false)
    await frames.stop()
}

@Test func discardingWhileAnEarlySaveWaitsSavesNothing() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(1)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(movingFrame(0))

    let save = try #require(await frames.saveBuffered(capturedIn: recent))
    try await waitUntil { gate.asked.contains(where: isSettle) }
    await frames.discardBuffered()
    gate.release()
    await save.value

    #expect(try savedFrames(test).isEmpty)
    #expect(test.allFiles().allSatisfy { $0.hasPrefix("recall.db") })

    await frames.handle(squareFrame(x: 40, at: 0.5))
    clock.set(6)
    await frames.handle(squareFrame(x: 150, at: 5))
    gate.release()
    try await Task.sleep(for: .milliseconds(100))
    #expect(try savedFrames(test).isEmpty)
    #expect(await frames.frameCounts().segmentsSaved == 0)
    await frames.stop()
}

@Test func pausingWhileAnEarlySaveWaitsSavesNothing() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(1)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(movingFrame(0))

    let save = try #require(await frames.saveBuffered(capturedIn: recent))
    try await waitUntil { gate.asked.contains(where: isSettle) }
    await frames.apply(RecordingState(paused: true))
    gate.release()
    await save.value

    #expect(try savedFrames(test).isEmpty)
    #expect(test.allFiles().allSatisfy { $0.hasPrefix("recall.db") })
    #expect(await frames.saveBuffered(capturedIn: recent) == nil)
    await frames.stop()
}

@Test func goingAwayWhileAnEarlySaveWaitsSavesItLikeAnyOpenSegmentAndEndsTheRequest() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(1)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(movingFrame(0))

    _ = try #require(await frames.saveBuffered(capturedIn: recent))
    try await waitUntil { gate.asked.contains(where: isSettle) }
    var away = RecordingState()
    away.screenAway = true
    await frames.apply(away)

    #expect(try savedFrames(test).map(\.capturedAt) == [moment(0)])
    #expect(gate.asked.isEmpty)
    #expect(await frames.saveBuffered(capturedIn: recent) == nil)

    await frames.apply(RecordingState())
    await frames.handle(squareFrame(x: 150, at: 0.5))
    clock.set(30)
    await frames.handle(squareFrame(x: 0, at: 25))
    try await Task.sleep(for: .milliseconds(100))
    #expect(try savedFrames(test).count == 1)
    await frames.stop()
}

@Test func aClearedFrameIsSavedWithinFiveSecondsOfItsCapture() async throws {
    let timing = EarlySaveTiming()
    #expect(timing.settle <= 5)
    #expect(timing.holdChecks.contains { $0 <= 5 })
    #expect(timing.holdWindow == HeldFrames.longestHold)
    #expect(timing.spacing >= timing.holdWindow)

    let test = try VisualTestFolder()
    let clock = TestClock(0.5)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(movingFrame(0))

    let save = try #require(await frames.saveBuffered(capturedIn: recent))
    try await waitUntil { gate.asked.contains(where: isSettle) }
    let waits = gate.asked.filter(isSettle)
    #expect(waits.count == 1)
    #expect(abs((waits.first ?? 0) - (timing.settle - 0.5)) < 0.001)

    clock.set(timing.settle)
    gate.release(isSettle)
    await save.value
    #expect(try savedFrames(test).map(\.capturedAt) == [moment(0)])
    await frames.stop()
}

@Test func stoppingWhileAnEarlySaveWaitsSavesItAtOnce() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(1)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(movingFrame(0))

    _ = try #require(await frames.saveBuffered(capturedIn: recent))
    try await waitUntil { gate.asked.contains(where: isSettle) }
    await frames.stop()

    #expect(try savedFrames(test).map(\.capturedAt) == [moment(0)])
    #expect(try savedSegments(test).count == 1)
    #expect(gate.asked.isEmpty)
}

@Test func repeatedRequestsShareOneSaveAndAreSpacedOut() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(60)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(movingFrame(0))
    await frames.handle(movingFrame(3))

    let first = try #require(await frames.saveBuffered(capturedIn: recent))
    let second = try #require(await frames.saveBuffered(capturedIn: recent))
    #expect(first == second)
    await first.value
    #expect(await frames.frameCounts().segmentsSaved == 1)

    clock.set(63)
    await frames.handle(movingFrame(62))
    let soon = await frames.saveBuffered(capturedIn: recent)
    await soon?.value
    #expect(await frames.frameCounts().segmentsSaved == 1)
    #expect(try savedFrames(test).count == 2)

    clock.set(75)
    let later = try #require(await frames.saveBuffered(capturedIn: recent))
    await later.value
    #expect(await frames.frameCounts().segmentsSaved == 2)
    #expect(try savedFrames(test).count == 3)
    await frames.stop()
}

@Test func nothingIsSavedEarlyWhilePausedAwayStoppedOrForOlderMoments() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(60)
    let gate = WaitGate()
    let away = Flag()
    let frames = recorder(test, clock: clock, gate: gate, isAway: { away.isSet })
    #expect(await frames.saveBuffered(capturedIn: recent) == nil)

    try await frames.start()
    await frames.handle(movingFrame(0))
    #expect(await frames.saveBuffered(capturedIn: [moment(-900)...moment(-700)]) == nil)
    #expect(await frames.saveBuffered(capturedIn: [moment(70)...moment(90)]) == nil)
    #expect(await frames.saveBuffered(capturedIn: [moment(1)...moment(10)]) == nil)
    #expect(await frames.saveBuffered(capturedIn: []) == nil)

    away.set(true)
    #expect(await frames.saveBuffered(capturedIn: recent) == nil)
    away.set(false)
    #expect(try savedFrames(test).isEmpty)

    let save = try #require(await frames.saveBuffered(capturedIn: recent))
    await save.value
    #expect(try savedFrames(test).count == 1)
    await frames.stop()
}

@Test func aBlockedWindowIsNeverSavedEarly() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(10)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(movingFrame(0), blockedBy: .privateWindow)

    #expect(await frames.saveBuffered(capturedIn: recent) == nil)
    clock.set(30)
    gate.release()
    try await Task.sleep(for: .milliseconds(100))
    await frames.stop()

    #expect(await frames.frameCounts().droppedForPrivacy == 1)
    #expect(try savedFrames(test).isEmpty)
    #expect(test.allFiles().allSatisfy { $0.hasPrefix("recall.db") })
}

@Test func aMomentWrittenWhileTheSaveSettlesStillGetsItsFrame() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(1)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(movingFrame(0))

    let save = try #require(await frames.saveBuffered(capturedIn: recent))
    try await waitUntil { gate.asked.contains(where: isSettle) }
    #expect(try savedFrames(test).isEmpty)
    try test.context.database.moments.insert(
        Moment(
            timestamp: moment(1.5),
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Plan",
            text: "plan",
            source: .accessibility
        )
    )
    clock.set(4)
    gate.release(isSettle)
    await save.value

    let rowID = try test.context.database.moments.rowID(atOrBefore: moment(2))
    #expect(rowID != nil)
    #expect(try savedFrames(test).first?.momentRowID == rowID)
    await frames.stop()
}

@Test func framesSavedEarlyAreRemovedByAnOrdinaryDelete() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(60)
    let gate = WaitGate()
    let frames = recorder(test, clock: clock, gate: gate)
    try await frames.start()
    await frames.handle(movingFrame(0))
    await frames.handle(movingFrame(3))
    let save = try #require(await frames.saveBuffered(capturedIn: recent))
    await save.value

    await frames.discardBuffered()
    let deleted = try test.context.database.deleteRecords(from: moment(-10), to: moment(100))

    #expect(deleted.frames == 2)
    #expect(deleted.videoSegments.count == 1)
    #expect(try savedFrames(test).isEmpty)
    #expect(try savedSegments(test).isEmpty)
    await frames.stop()
}

@Test func anEarlySaveAddsOneSegmentAndLosesNoFrame() async throws {
    let whole = try VisualTestFolder()
    let split = try VisualTestFolder()
    let clock = TestClock(30)
    let gate = WaitGate()
    let one = recorder(whole, clock: clock, gate: gate)
    let two = recorder(split, clock: clock, gate: gate)
    try await one.start()
    try await two.start()

    for second in 0..<20 {
        await one.handle(movingFrame(Double(second)))
        await two.handle(movingFrame(Double(second)))
    }
    let save = try #require(await two.saveBuffered(capturedIn: recent))
    await save.value
    for second in 32..<52 {
        clock.set(Double(second) + 1)
        await one.handle(movingFrame(Double(second)))
        await two.handle(movingFrame(Double(second)))
    }
    await one.stop()
    await two.stop()

    let single = await one.frameCounts()
    let double = await two.frameCounts()
    #expect(single.kept == 40)
    #expect(double.kept == 40)
    #expect(single.segmentsSaved == 1)
    #expect(double.segmentsSaved == 2)
    let together = try savedFrames(whole).map(\.capturedAt)
    let apart = try savedFrames(split).map(\.capturedAt)
    #expect(apart == together)
    #expect(double.bytesWritten < single.bytesWritten + 64 * 1_024)
}

@Test func anEarlySaveWaitsForAFrameThatIsStillBeingEncoded() async throws {
    let test = try VisualTestFolder()
    let clock = TestClock(60)
    let gate = WaitGate()
    let log = EncoderLog()
    let frames = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { clock.now },
        makeEncoder: { width, height in SlowAppendEncoder(width: width, height: height, log: log) },
        earlySaveTiming: EarlySaveTiming(holdChecks: [20, 40], wait: { await gate.wait($0) })
    )
    try await frames.start()
    await frames.handle(movingFrame(0))
    let second = Task { await frames.handle(movingFrame(3)) }
    try await waitUntil { log.isHolding }

    let save = try #require(await frames.saveBuffered(capturedIn: recent))
    try await Task.sleep(for: .milliseconds(100))
    #expect(log.finishes == 0)

    log.letGo()
    await second.value
    await save.value
    #expect(log.finishes == 1)
    #expect(!log.finishedWhileAppending)
    #expect(try savedFrames(test).map(\.capturedAt) == [moment(0), moment(3)])
    await frames.stop()
}
