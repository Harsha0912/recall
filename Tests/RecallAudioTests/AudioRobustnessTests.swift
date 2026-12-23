import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing
import os

@testable import RecallAudio

private func makeRecorder(
    mic: FakeAudioInput,
    handler: CollectingHandler = CollectingHandler(),
    now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
    isAway: @escaping @Sendable () -> Bool = { false },
    timing: RetryTiming = .fast
) throws -> AudioRecorder {
    let context = try makeTestContext()
    return AudioRecorder(
        context: context,
        chunkHandler: handler,
        inputs: [.mic: mic],
        options: AudioRecorderOptions(streams: [.mic]),
        timing: timing,
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false,
        isAway: isAway,
        now: now
    )
}

private final class RetryGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var asked = 0

    var asks: Int { lock.withLock { asked } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let go = lock.withLock {
                asked += 1
                if opened { return true }
                waiters.append(continuation)
                return false
            }
            if go { continuation.resume() }
        }
    }

    func open() {
        let waiting = lock.withLock {
            opened = true
            defer { waiters.removeAll() }
            return waiters
        }
        waiting.forEach { $0.resume() }
    }
}

private func lockDuringAStartAndUnlockDuringItsCleanup(
    mic: FakeAudioInput,
    recorder: AudioRecorder,
    away: AwayFlag
) async throws {
    let starting = Task { try await recorder.start() }
    try await waitUntil("the microphone's start to be held") { mic.isHoldingStart }
    mic.push(Array(repeating: 0.5, count: Int(TestAudio.rate)), startingAt: Date())
    away.set(true)
    var locked = RecordingState()
    locked.isAway = true
    await recorder.apply(locked)
    mic.releaseStart()
    try await waitUntil("the microphone's stop to be held") { mic.isHoldingStop }
    away.set(false)
    await recorder.apply(RecordingState())
    #expect(mic.startCount == 1)
    mic.releaseStop()
    try await starting.value
}

private func pauseDuringADeviceChangeStop(
    mic: FakeAudioInput,
    recorder: AudioRecorder
) async throws {
    mic.interrupt()
    try await waitUntil("the microphone's stop to be held") { mic.isHoldingStop }
    let pausing = Task { await recorder.apply(RecordingState(paused: true)) }
    try await waitUntil("the pause to reach the microphone") {
        await recorder.statusLine().contains("still closing")
    }
    mic.releaseStop()
    await pausing.value
}

private final class AwayFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var away = false

    var isOn: Bool { lock.withLock { away } }

    func set(_ on: Bool) {
        lock.withLock { away = on }
    }
}

private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = ContinuousClock.now

    var now: ContinuousClock.Instant { lock.withLock { current } }

    func advance(by duration: Duration) {
        lock.withLock { current += duration }
    }
}

@Test func aMissingPermissionIsReportedAndCheckedCalmly() async throws {
    let mic = FakeAudioInput(permission: .missing("Microphone"))
    let recorder = try makeRecorder(mic: mic)

    let started = Date()
    try await recorder.start()
    try await waitUntil("three permission checks") { mic.permissionChecks >= 3 }
    let checks = mic.permissionChecks
    let seconds = Date().timeIntervalSince(started)

    #expect(await recorder.statusLine() == "mic needs Microphone permission, 0 clips saved")
    #expect(mic.startCount == 0)
    #expect(Double(checks) <= seconds / 0.1 + 1)
    await recorder.stop()
}

@Test func aMicrophoneInUseIsRetriedWithGrowingWaits() async throws {
    let mic = FakeAudioInput(failingStarts: 3)
    let recorder = try makeRecorder(mic: mic)

    try await recorder.start()
    #expect(await recorder.statusLine().hasPrefix("mic waiting to retry"))

    try await waitUntil("the microphone to record") {
        await recorder.statusLine() == "mic recording, 0 clips saved"
    }
    #expect(mic.isRunning)
    #expect(mic.startCount == 4)
    await recorder.stop()
}

@Test func aDeviceChangeSavesTheChunkAndStartsAgain() async throws {
    let mic = FakeAudioInput()
    let recorder = try makeRecorder(mic: mic)
    try await recorder.start()
    mic.push(TestAudio.syllables(seconds: 6), startingAt: Date())

    mic.interrupt()

    try await waitUntil("the microphone to record with one saved clip") {
        await recorder.statusLine() == "mic recording, 1 clip saved"
    }
    #expect(mic.startCount == 2)
    await recorder.stop()
}

@Test func aDeviceChangeDuringStartIsNotLost() async throws {
    let mic = FakeAudioInput(stoppingStarts: 1)
    let recorder = try makeRecorder(mic: mic)

    try await recorder.start()

    try await waitUntil("the microphone's second start") { mic.startCount == 2 }
    try await waitUntil("the microphone to record") {
        await recorder.statusLine() == "mic recording, 0 clips saved"
    }
    await recorder.stop()
}

@Test func retryWaitsDoubleUpToAMinute() {
    let timing = RetryTiming.standard

    #expect(timing.delay(afterFailures: 1) == 5)
    #expect(timing.delay(afterFailures: 2) == 10)
    #expect(timing.delay(afterFailures: 4) == 40)
    #expect(timing.delay(afterFailures: 50) == 60)
}

@Test func pausingDuringADeviceChangeStopLeavesTheMicOff() async throws {
    let mic = FakeAudioInput(holdingStops: true)
    defer { mic.releaseStop() }
    let clock = ManualClock()
    let recorder = try makeRecorder(mic: mic, now: { clock.now })
    try await recorder.start()
    try await waitUntil("the microphone to record") {
        await recorder.statusLine() == "mic recording, 0 clips saved"
    }

    try await pauseDuringADeviceChangeStop(mic: mic, recorder: recorder)

    #expect(try await staysFalse { mic.startCount > 1 })
    #expect(await recorder.statusLine() == "mic off, 0 clips saved")
    #expect(mic.startCount == 1)
    await recorder.stop()
}

@Test func pausingDuringADeviceChangeStopThrowsTheOpenChunkAway() async throws {
    let mic = FakeAudioInput(holdingStops: true)
    defer { mic.releaseStop() }
    let clock = ManualClock()
    let recorder = try makeRecorder(mic: mic, now: { clock.now })
    try await recorder.start()
    try await waitUntil("the microphone to record") {
        await recorder.statusLine() == "mic recording, 0 clips saved"
    }
    mic.push(TestAudio.syllables(seconds: 6), startingAt: Date())

    try await pauseDuringADeviceChangeStop(mic: mic, recorder: recorder)

    #expect(try await staysFalse { mic.isRunning })
    #expect(await recorder.statusLine() == "mic off, 0 clips saved")
    await recorder.stop()
}

@Test func aLockAfterPauseAndResumeDuringADeviceChangeStopStillThrowsTheChunkAway() async throws {
    let mic = FakeAudioInput(holdingStops: true)
    defer { mic.releaseStop() }
    let clock = ManualClock()
    let recorder = try makeRecorder(mic: mic, now: { clock.now })
    try await recorder.start()
    try await waitUntil("the microphone to record") {
        await recorder.statusLine() == "mic recording, 0 clips saved"
    }
    mic.push(TestAudio.syllables(seconds: 6), startingAt: Date())

    try await pauseDuringADeviceChangeStop(mic: mic, recorder: recorder)
    await recorder.apply(RecordingState(paused: false))
    var away = RecordingState()
    away.isAway = true
    await recorder.apply(away)

    #expect(try await staysFalse { mic.isRunning })
    #expect(await recorder.statusLine() == "mic off, 0 clips saved")
    await recorder.stop()
}

@Test func audioAfterAPauseAndResumeDuringAStartIsKept() async throws {
    let mic = FakeAudioInput(stoppingStarts: 1, holdingStoppingStarts: true)
    let handler = CollectingHandler()
    let recorder = try makeRecorder(mic: mic, handler: handler)
    let starting = Task { try await recorder.start() }
    defer { mic.releaseStart() }
    try await waitUntil("the microphone's start to be held") { mic.isHoldingStart }
    await recorder.apply(RecordingState(paused: true))
    await recorder.apply(RecordingState(paused: false))
    try await Task.sleep(for: .milliseconds(10))
    mic.push(TestAudio.syllables(seconds: 3), startingAt: Date())
    #expect(mic.startCount == 1)
    #expect(mic.isHoldingStart)
    mic.releaseStart()
    try await starting.value

    try await waitUntil("one clip in the handler") { handler.chunks.count == 1 }
    let seconds = handler.chunks.map {
        Double($0.samples.count) / Double(AudioChunk.transcriptionSampleRate)
    }
    #expect(seconds.count == 1 && seconds[0] <= 3.5)
    await recorder.stop()
}

@Test func audioAfterAPauseDuringAStartIsNotKept() async throws {
    let mic = FakeAudioInput(stoppingStarts: 1, holdingStoppingStarts: true)
    let handler = CollectingHandler()
    let recorder = try makeRecorder(mic: mic, handler: handler)
    let starting = Task { try await recorder.start() }
    defer { mic.releaseStart() }
    try await waitUntil("the microphone's start to be held") { mic.isHoldingStart }
    await recorder.apply(RecordingState(paused: true))
    mic.push(TestAudio.syllables(seconds: 3), startingAt: Date())
    #expect(mic.isHoldingStart)
    mic.releaseStart()
    try await starting.value

    #expect(await recorder.statusLine() == "mic off, 0 clips saved")
    #expect(!mic.isRunning)
    await recorder.stop()
    #expect(handler.chunks.isEmpty)
    #expect(mic.startCount == 1)
}

@Test func audioHeardBeforeAResumeDuringAStartIsNotKept() async throws {
    let clock = ManualClock()
    let mic = FakeAudioInput(stoppingStarts: 1, holdingStoppingStarts: true)
    let handler = CollectingHandler()
    let recorder = try makeRecorder(mic: mic, handler: handler, now: { clock.now })
    let starting = Task { try await recorder.start() }
    defer { mic.releaseStart() }
    try await waitUntil("the microphone's start to be held") { mic.isHoldingStart }
    let began = Date()
    let origin = clock.now
    let heardBeforeResume = { (from: Double, seconds: Double) in
        mic.push(
            Array(repeating: 0.5, count: Int((seconds * TestAudio.rate).rounded())),
            startingAt: began.addingTimeInterval(from),
            heardAt: origin + .milliseconds(Int64((from * 1000).rounded()))
        )
    }

    clock.advance(by: .seconds(1))
    heardBeforeResume(0, 1)
    await recorder.apply(RecordingState(paused: true))
    clock.advance(by: .milliseconds(1500))
    heardBeforeResume(1, 1.5)
    clock.advance(by: .milliseconds(500))
    await recorder.apply(RecordingState(paused: false))
    heardBeforeResume(2.5, 0.45)
    heardBeforeResume(2.95, 0.1)
    mic.push(
        TestAudio.syllables(seconds: 3),
        startingAt: began.addingTimeInterval(3),
        heardAt: origin + .seconds(3)
    )
    #expect(mic.startCount == 1)
    #expect(mic.isHoldingStart)
    mic.releaseStart()
    try await starting.value

    try await waitUntil("one clip in the handler") { handler.chunks.count == 1 }
    let chunks = handler.chunks
    #expect(chunks.count == 1)
    #expect(chunks.allSatisfy { $0.samples.allSatisfy { abs($0) < 0.4 } })
    #expect(chunks.allSatisfy { $0.startedAt >= began.addingTimeInterval(3) })
    #expect(chunks.allSatisfy { abs($0.duration - 3) < 0.05 })
    await recorder.stop()
}

@Test(arguments: [false, true])
func audioHeardWhileLockedDuringAStartIsNotKeptAfterTheUnlock(
    pausedDuringTheStart: Bool
) async throws {
    let clock = ManualClock()
    let away = AwayFlag()
    let mic = FakeAudioInput(stoppingStarts: 1, holdingStoppingStarts: true)
    let handler = CollectingHandler()
    let recorder = try makeRecorder(
        mic: mic,
        handler: handler,
        now: { clock.now },
        isAway: { away.isOn }
    )
    if !pausedDuringTheStart {
        await recorder.apply(RecordingState(paused: true))
    }
    let starting = Task {
        try await recorder.start()
        await recorder.apply(RecordingState())
    }
    defer { mic.releaseStart() }
    try await waitUntil("the microphone's start to be held") { mic.isHoldingStart }
    if pausedDuringTheStart {
        await recorder.apply(RecordingState(paused: true))
        await recorder.apply(RecordingState())
    }
    let began = Date()
    let origin = clock.now

    mic.push(TestAudio.syllables(seconds: 1.5), startingAt: began, heardAt: origin)
    clock.advance(by: .milliseconds(1600))
    away.set(true)
    var locked = RecordingState()
    locked.isAway = true
    await recorder.apply(locked)
    clock.advance(by: .milliseconds(800))
    away.set(false)
    await recorder.apply(RecordingState())
    mic.push(
        Array(repeating: 0.5, count: Int(0.8 * TestAudio.rate)),
        startingAt: began.addingTimeInterval(1.6),
        heardAt: origin + .milliseconds(1600)
    )
    mic.push(
        TestAudio.syllables(seconds: 3),
        startingAt: began.addingTimeInterval(2.4),
        heardAt: origin + .milliseconds(2400)
    )
    #expect(mic.startCount == 1)
    #expect(mic.isHoldingStart)
    mic.releaseStart()
    try await starting.value

    try await waitUntil("two clips in the handler") { handler.chunks.count == 2 }
    let chunks = handler.chunks
    #expect(chunks.count == 2)
    #expect(chunks.allSatisfy { $0.samples.allSatisfy { abs($0) < 0.4 } })
    #expect(chunks.map { ($0.duration * 10).rounded() / 10 } == [1.5, 3])
    #expect(chunks.last.map { $0.startedAt >= began.addingTimeInterval(2.4) } == true)
    #expect(chunks.last?.startsNewStretch == true)
    await recorder.stop()
}

@Test func anUnlockDuringTheCleanupOfALockedStartStartsTheMicAgain() async throws {
    let away = AwayFlag()
    let mic = FakeAudioInput(stoppingStarts: 1, holdingStoppingStarts: true, holdingStops: true)
    let handler = CollectingHandler()
    let recorder = try makeRecorder(mic: mic, handler: handler, isAway: { away.isOn })
    defer {
        mic.releaseStart()
        mic.releaseStop()
    }
    try await lockDuringAStartAndUnlockDuringItsCleanup(mic: mic, recorder: recorder, away: away)

    try await waitUntil("the microphone to record") {
        await recorder.statusLine() == "mic recording, 0 clips saved"
    }
    #expect(mic.startCount == 2)
    mic.push(TestAudio.syllables(seconds: 3), startingAt: Date())
    await recorder.stop()
    #expect(handler.chunks.count == 1)
    #expect(handler.chunks.allSatisfy { $0.samples.allSatisfy { abs($0) < 0.4 } })
}

@Test func aPauseBeforeTheRestartAfterThatUnlockKeepsTheMicOff() async throws {
    let away = AwayFlag()
    let gate = RetryGate()
    var timing = RetryTiming.fast
    timing.wait = { _ in await gate.wait() }
    let mic = FakeAudioInput(stoppingStarts: 1, holdingStoppingStarts: true, holdingStops: true)
    let handler = CollectingHandler()
    let recorder = try makeRecorder(
        mic: mic,
        handler: handler,
        isAway: { away.isOn },
        timing: timing
    )
    defer {
        mic.releaseStart()
        mic.releaseStop()
        gate.open()
    }
    try await lockDuringAStartAndUnlockDuringItsCleanup(mic: mic, recorder: recorder, away: away)
    try await waitUntil("the retry to wait") { gate.asks == 1 }

    await recorder.apply(RecordingState(paused: true))
    gate.open()

    #expect(try await staysFalse { mic.startCount > 1 })
    #expect(await recorder.statusLine() == "mic off, 0 clips saved")
    #expect(!mic.isRunning)
    await recorder.stop()
    #expect(handler.chunks.isEmpty)
}

@Test func pausingWhileWaitingForPermissionStopsChecking() async throws {
    let mic = FakeAudioInput(permission: .missing("Microphone"))
    let recorder = try makeRecorder(mic: mic)
    try await recorder.start()

    await recorder.apply(RecordingState(paused: true))
    let checks = mic.permissionChecks
    try await Task.sleep(for: .milliseconds(300))

    #expect(mic.permissionChecks == checks)
    #expect(await recorder.statusLine() == "mic off, 0 clips saved")
    await recorder.stop()
}

@Test func aMissingMicrophoneIsNamedAndUsedOnceItIsConnected() async throws {
    let mic = FakeAudioInput(
        failingStarts: 3,
        failingWith: AudioInputError.noDevice("microphone")
    )
    let waits = OSAllocatedUnfairLock(initialState: [TimeInterval]())
    let gate = RetryGate()
    let recorder = try makeRecorder(
        mic: mic,
        timing: RetryTiming(wait: { seconds in
            waits.withLock { $0.append(seconds) }
            await gate.wait()
        })
    )

    try await recorder.start()
    #expect(await recorder.statusLine() == "mic not connected, 0 clips saved")
    gate.open()

    try await waitUntil("the microphone to record") {
        await recorder.statusLine() == "mic recording, 0 clips saved"
    }
    #expect(waits.withLock { $0 } == [5, 5, 5])
    await recorder.stop()
}

@Test func unpluggingTheLastMicrophoneKeepsWhatWasSaidAndWaitsForAnother() async throws {
    let mic = FakeAudioInput(failingWith: AudioInputError.noDevice("microphone"))
    let gate = RetryGate()
    let recorder = try makeRecorder(mic: mic, timing: RetryTiming(wait: { _ in await gate.wait() }))
    try await recorder.start()
    mic.push(TestAudio.syllables(seconds: 6), startingAt: Date())

    mic.failStarts(1)
    mic.interrupt()
    try await waitUntil("the retry to wait") { gate.asks == 1 }
    gate.open()

    try await waitUntil("the microphone to record with one saved clip") {
        await recorder.statusLine() == "mic recording, 1 clip saved"
    }
    #expect(mic.startCount == 3)
    await recorder.stop()
}
