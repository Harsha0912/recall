import Foundation
import RecallCore
import Testing

@testable import RecallKit

private final class StepClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 0

    var now: Date { lock.withLock { at(seconds) } }

    func set(_ value: TimeInterval) {
        lock.withLock { seconds = value }
    }
}

private final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [(seconds: TimeInterval, resume: CheckedContinuation<Void, Never>)] = []
    private var total = 0

    var asked: [TimeInterval] { lock.withLock { held.map(\.seconds) } }
    var count: Int { lock.withLock { total } }

    func wait(_ seconds: TimeInterval) async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                held.append((seconds, continuation))
                total += 1
            }
        }
    }

    func release() {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { held = [] }
            return held.map(\.resume)
        }
        for continuation in ready {
            continuation.resume()
        }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true

    var isSet: Bool { lock.withLock { value } }

    func set(_ next: Bool) {
        lock.withLock { value = next }
    }
}

private actor AnsweringSource: CaptureSource {
    nonisolated let name = "Frames"
    private(set) var asked: [[ClosedRange<Date>]] = []
    private(set) var discards = 0
    private var answers: [EarlySaveRetry?]
    private let firstAsk: Waits?

    init(answers: [EarlySaveRetry?], holdingFirstAsk firstAsk: Waits? = nil) {
        self.answers = answers
        self.firstAsk = firstAsk
    }

    func discardBuffered() async {
        discards += 1
    }

    func start() async throws {}
    func stop() async {}
    func statusLine() async -> String { "fine" }
    func apply(_ state: RecordingState) async {}

    func askToSaveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> EarlySaveAnswer {
        asked.append(ranges)
        if asked.count == 1 { await firstAsk?.wait(0) }
        let retry = answers.isEmpty ? nil : answers.removeFirst()
        return EarlySaveAnswer(save: nil, retry: retry)
    }
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ offset: TimeInterval) -> Date { start.addingTimeInterval(offset) }

private let first = [at(0)...at(2)]
private let second = [at(1)...at(4)]

private func gap(_ ranges: [ClosedRange<Date>]) -> EarlySaveRetry {
    EarlySaveRetry(at: at(10), ranges: ranges)
}

private func started(
    _ source: AnsweringSource,
    clock: StepClock,
    waits: Waits
) async throws -> (LiveSources, URL) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let control = RecordingControl(dataDirectory: folder)
    try control.write(RecordingState())
    let live = LiveSources(
        sources: [source],
        now: { clock.now },
        retryWait: { await waits.wait($0) }
    )
    await live.start(control: control)
    return (live, folder)
}

@Test func turnedAwayAsksAreSentOnceMoreTogetherWhenTheRecorderSaysTheGapEnds() async throws {
    let clock = StepClock()
    let waits = Waits()
    let source = AnsweringSource(answers: [gap(first), gap(second), nil])
    let (live, folder) = try await started(source, clock: clock, waits: waits)
    defer { try? FileManager.default.removeItem(at: folder) }

    clock.set(2)
    let one = Task { await live.saveBuffered(capturedIn: first) }
    try await waitFor(within: 10) { waits.asked == [8] }
    clock.set(4)
    let two = Task { await live.saveBuffered(capturedIn: second) }
    try await waitFor(within: 10) { await source.asked.count == 2 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(waits.count == 1)

    clock.set(10)
    waits.release()
    await one.value
    await two.value

    #expect(await source.asked == [first, second, first + second])
    #expect(waits.count == 1)
    await live.stop()
}

@Test func aRetryTheRecorderTurnsAwayAgainIsNotRetried() async throws {
    let clock = StepClock()
    let waits = Waits()
    let source = AnsweringSource(answers: [gap(first), gap(first), gap(first)])
    let (live, folder) = try await started(source, clock: clock, waits: waits)
    defer { try? FileManager.default.removeItem(at: folder) }

    clock.set(2)
    let ask = Task { await live.saveBuffered(capturedIn: first) }
    try await waitFor(within: 10) { !waits.asked.isEmpty }
    clock.set(10)
    waits.release()
    await ask.value
    try await Task.sleep(for: .milliseconds(50))

    #expect(await source.asked.count == 2)
    #expect(waits.count == 1)
    await live.stop()
}

@Test func aPauseWrittenBeforeTheGapEndsStopsTheRetry() async throws {
    let clock = StepClock()
    let waits = Waits()
    let source = AnsweringSource(answers: [gap(first)])
    let (live, folder) = try await started(source, clock: clock, waits: waits)
    defer { try? FileManager.default.removeItem(at: folder) }

    clock.set(2)
    let ask = Task { await live.saveBuffered(capturedIn: first) }
    try await waitFor(within: 10) { !waits.asked.isEmpty }
    try RecordingControl(dataDirectory: folder).write(RecordingState(paused: true))
    clock.set(10)
    waits.release()
    await ask.value

    #expect(await source.asked == [first])
    await live.stop()
}

@Test func aDiscardOrStopBeforeTheGapEndsDropsTheRetry() async throws {
    for ending in ["discard", "stop"] {
        let clock = StepClock()
        let waits = Waits()
        let source = AnsweringSource(answers: [gap(first)])
        let (live, folder) = try await started(source, clock: clock, waits: waits)
        defer { try? FileManager.default.removeItem(at: folder) }

        clock.set(2)
        let ask = Task { await live.saveBuffered(capturedIn: first) }
        try await waitFor(within: 10) { !waits.asked.isEmpty }
        if ending == "discard" {
            await live.discardBuffered()
        } else {
            await live.stop()
        }
        clock.set(10)
        waits.release()
        await ask.value

        #expect(await source.asked == [first], "\(ending)")
        await live.stop()
    }
}

@Test func aWithdrawnAskIsLeftOutOfTheRetry() async throws {
    let clock = StepClock()
    let waits = Waits()
    let source = AnsweringSource(answers: [gap(first), gap(second), nil])
    let (live, folder) = try await started(source, clock: clock, waits: waits)
    defer { try? FileManager.default.removeItem(at: folder) }
    let wanted = Flag()

    clock.set(2)
    let one = Task {
        await live.saveBuffered(capturedIn: first, isWanted: { wanted.isSet })
    }
    try await waitFor(within: 10) { !waits.asked.isEmpty }
    let two = Task { await live.saveBuffered(capturedIn: second) }
    try await waitFor(within: 10) { await source.asked.count == 2 }

    wanted.set(false)
    clock.set(10)
    waits.release()
    await one.value
    await two.value

    #expect(await source.asked == [first, second, second])
    await live.stop()
}

@Test func aGapEndFarAheadAfterTheClockMovesBackWaitsNoLongerThanTheLimit() async throws {
    let clock = StepClock()
    let waits = Waits()
    let far = EarlySaveRetry(at: at(3_600), ranges: first)
    let source = AnsweringSource(answers: [far, nil])
    let (live, folder) = try await started(source, clock: clock, waits: waits)
    defer { try? FileManager.default.removeItem(at: folder) }

    let ask = Task { await live.saveBuffered(capturedIn: first) }
    try await waitFor(within: 10) { !waits.asked.isEmpty }
    #expect(waits.asked == [LiveSources.longestRetryWait])
    waits.release()
    try await waitFor(within: 10) { waits.count == 2 }
    #expect(waits.asked == [LiveSources.longestRetryWait])
    waits.release()
    await ask.value

    #expect(await source.asked == [first, first])
    #expect(waits.count == 2)
    await live.stop()
}

@Test func aRetryThatWakesBeforeTheGapEndsWaitsOutTheRest() async throws {
    let clock = StepClock()
    let waits = Waits()
    let source = AnsweringSource(answers: [gap(first), nil])
    let (live, folder) = try await started(source, clock: clock, waits: waits)
    defer { try? FileManager.default.removeItem(at: folder) }

    clock.set(2)
    let ask = Task { await live.saveBuffered(capturedIn: first) }
    try await waitFor(within: 10) { waits.asked == [8] }
    clock.set(9.5)
    waits.release()
    try await waitFor(within: 10) { waits.asked == [0.5] }
    #expect(await source.asked == [first])

    clock.set(10)
    waits.release()
    await ask.value
    #expect(await source.asked == [first, first])
    await live.stop()
}

@Test func aRetryThatLandsInANewerGapIsTriedOnceMoreAndNoFurther() async throws {
    let clock = StepClock()
    let waits = Waits()
    let newer = EarlySaveRetry(at: at(20), ranges: first)
    let newest = EarlySaveRetry(at: at(30), ranges: second)
    let source = AnsweringSource(answers: [gap(first), newer, newest])
    let (live, folder) = try await started(source, clock: clock, waits: waits)
    defer { try? FileManager.default.removeItem(at: folder) }

    clock.set(2)
    let ask = Task { await live.saveBuffered(capturedIn: first) }
    try await waitFor(within: 10) { waits.asked == [8] }
    clock.set(10)
    waits.release()
    try await waitFor(within: 10) { waits.asked == [10] }
    clock.set(15)
    let joining = Task { await live.saveBuffered(capturedIn: second) }
    try await waitFor(within: 10) { await source.asked.count == 3 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(waits.count == 2)

    clock.set(20)
    waits.release()
    await ask.value
    await joining.value
    try await Task.sleep(for: .milliseconds(50))

    #expect(await source.asked == [first, first, second, first + second])
    #expect(waits.count == 2)
    await live.stop()
}

@Test func anAskQueuedBehindADiscardStillGetsItsRetry() async throws {
    let clock = StepClock()
    let waits = Waits()
    let held = Waits()
    let source = AnsweringSource(answers: [nil, gap(second), nil], holdingFirstAsk: held)
    let (live, folder) = try await started(source, clock: clock, waits: waits)
    defer { try? FileManager.default.removeItem(at: folder) }

    let blocking = Task { await live.saveBuffered(capturedIn: first) }
    try await waitFor(within: 10) { held.count == 1 }
    let discard = Task { await live.discardBuffered() }
    try await Task.sleep(for: .milliseconds(50))
    clock.set(2)
    let ask = Task { await live.saveBuffered(capturedIn: second) }
    try await Task.sleep(for: .milliseconds(50))
    #expect(await source.discards == 0)

    held.release()
    await blocking.value
    await discard.value
    try await waitFor(within: 10) { waits.asked == [8] }
    #expect(await source.discards == 1)
    #expect(await source.asked == [first, second])

    clock.set(10)
    waits.release()
    await ask.value
    #expect(await source.asked == [first, second, second])
    await live.stop()
}
