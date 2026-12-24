import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallAudio

private final class HeldRetries: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var asked: [TimeInterval] = []
    private var finished = 0

    var asks: [TimeInterval] { lock.withLock { asked } }
    var ended: Int { lock.withLock { finished } }

    func wait(_ delay: TimeInterval) async {
        await withCheckedContinuation { continuation in
            let isOpen = lock.withLock {
                asked.append(delay)
                if !opened { waiters.append(continuation) }
                return opened
            }
            if isOpen { continuation.resume() }
        }
        lock.withLock { finished += 1 }
    }

    func releaseOldest() {
        lock.withLock { waiters.removeFirst() }.resume()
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

private struct Rig {
    let mic: FakeAudioInput
    let system: FakeAudioInput
    let handler = CollectingHandler()
    let retries = HeldRetries()
    let context: CaptureContext
    let recorder: AudioRecorder

    init(
        mic: AudioPermission = .missing("Microphone"),
        system: AudioPermission = .granted,
        holdingStart: Bool = false
    ) async throws {
        self.mic = FakeAudioInput(
            permission: mic,
            stoppingStarts: holdingStart ? 1 : 0,
            holdingStoppingStarts: holdingStart
        )
        self.system = FakeAudioInput(permission: system)
        context = try makeTestContext()
        recorder = AudioRecorder(
            context: context,
            chunkHandler: handler,
            inputs: [.mic: self.mic, .system: self.system],
            options: AudioRecorderOptions(),
            timing: RetryTiming(wait: { [retries] in await retries.wait($0) }),
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false
        )
        await recorder.apply(RecordingState(callMode: true))
        try await recorder.start()
    }

    func retriesAsked(_ count: Int) async throws {
        try await waitUntil { retries.asks.count == count }
    }

    func finish() async throws {
        mic.finishDeviceLookup()
        mic.releaseStart()
        retries.open()
        await recorder.stop()
        try FileManager.default.removeItem(at: context.dataDirectory)
    }
}

@Test func soundIsRecordedAsSoonAsThePermissionArrives() async throws {
    let rig = try await Rig()
    try await rig.retriesAsked(1)
    #expect(rig.retries.asks == [30])
    #expect(!rig.mic.isRunning)

    rig.mic.allow(.granted)
    await rig.recorder.microphoneAllowed()

    #expect(rig.mic.isRunning && rig.system.isRunning)
    let line = await rig.recorder.statusLine()
    #expect(line == "mic recording, system recording, 0 clips saved")
    rig.mic.push(TestAudio.syllables(seconds: 31), startingAt: Date())
    try await waitUntil { rig.handler.chunks.count == 1 }

    rig.retries.open()
    try await waitUntil { rig.retries.ended == 1 }
    await rig.recorder.microphoneAllowed()
    #expect(rig.mic.startCount == 1 && rig.system.startCount == 1)
    try await rig.finish()
}

@Test func theMicrophonePermissionLeavesSystemSoundAlone() async throws {
    let rig = try await Rig(system: .missing("Screen Recording"))
    try await rig.retriesAsked(2)

    rig.mic.allow(.granted)
    rig.system.allow(.granted)
    await rig.recorder.microphoneAllowed()

    #expect(rig.mic.isRunning && rig.system.startCount == 0)
    #expect(rig.retries.asks.count == 2)
    try await rig.finish()
}

@Test func aPermissionThatFlickersNeverStartsTwoRecordersOrEndsAPause() async throws {
    let rig = try await Rig()
    try await rig.retriesAsked(1)
    for permission in [AudioPermission.granted, .missing("Microphone"), .granted] {
        rig.mic.allow(permission)
        async let first: Void = rig.recorder.microphoneAllowed()
        async let second: Void = rig.recorder.microphoneAllowed()
        _ = await (first, second)
    }
    #expect(rig.mic.isRunning && rig.mic.startCount == 1)

    await rig.recorder.apply(RecordingState(paused: true, callMode: true))
    for permission in [AudioPermission.missing("Microphone"), .granted] {
        rig.mic.allow(permission)
        await rig.recorder.microphoneAllowed()
    }
    #expect(!rig.mic.isRunning && rig.mic.startCount == 1)
    try await rig.finish()
}

@Test func aPermissionTakenAwayAgainStartsNothingAndTheNextOneDoes() async throws {
    let rig = try await Rig()
    try await rig.retriesAsked(1)

    rig.mic.allow(.granted)
    rig.mic.allow(.missing("Microphone"))
    await rig.recorder.microphoneAllowed()
    #expect(rig.mic.startCount == 0)
    #expect(rig.retries.asks.count == 1)

    rig.mic.allow(.granted)
    await rig.recorder.microphoneAllowed()
    #expect(rig.mic.isRunning && rig.system.startCount == 1)
    try await rig.finish()
}

private func hearsEarlierSpeech(_ mic: FakeAudioInput) {
    mic.push(TestAudio.syllables(seconds: 31), startingAt: Date().addingTimeInterval(-32))
}

@Test(arguments: [
    RecordingState(paused: true, callMode: true),
    {
        var locked = RecordingState(callMode: true)
        locked.isAway = true
        return locked
    }(),
])
func aPermissionDuringAPauseOrALockSavesNothing(_ stopped: RecordingState) async throws {
    let rig = try await Rig()
    try await rig.retriesAsked(1)
    await rig.recorder.apply(stopped)

    rig.mic.allow(.granted)
    await rig.recorder.microphoneAllowed()
    #expect(rig.mic.startCount == 0 && !rig.system.isRunning)
    #expect(await rig.recorder.statusLine() == "mic off, system off, 0 clips saved")

    await rig.recorder.apply(RecordingState(callMode: true))
    #expect(rig.mic.isRunning && rig.system.isRunning)
    try await rig.finish()
}

@Test func aPermissionStartsNoMicrophoneThatIsTurnedOff() async throws {
    let rig = try await Rig()
    try await rig.retriesAsked(1)
    var state = RecordingState(callMode: true)
    state.microphoneEnabled = false
    await rig.recorder.apply(state)

    rig.mic.allow(.granted)
    await rig.recorder.microphoneAllowed()

    #expect(rig.mic.startCount == 0 && rig.system.isRunning)
    try await rig.finish()
}

@Test func aPermissionDuringSleepStartsNothingUntilTheMacWakes() async throws {
    let rig = try await Rig()
    try await rig.retriesAsked(1)
    await rig.recorder.setAsleep(true, start: 1)

    rig.mic.allow(.granted)
    await rig.recorder.microphoneAllowed()
    #expect(rig.mic.startCount == 0 && !rig.system.isRunning)

    await rig.recorder.setAsleep(false, start: 1)
    #expect(rig.mic.isRunning && rig.system.isRunning)
    try await rig.finish()
}

@Test func theOldRetryDuringTheStartDoesNotStartItTwice() async throws {
    let rig = try await Rig()
    try await rig.retriesAsked(1)
    rig.mic.hangDeviceLookup()
    rig.mic.allow(.granted)
    let starting = Task { await rig.recorder.microphoneAllowed() }
    try await waitUntil { rig.mic.isLookingForDevice }

    rig.retries.open()
    try await waitUntil { rig.retries.ended == 1 }
    await rig.recorder.microphoneAllowed()
    rig.mic.finishDeviceLookup()
    await starting.value

    #expect(rig.mic.startCount == 1 && rig.mic.isRunning)
    try await rig.finish()
}

@Test(arguments: ["nothing", "a pause", "a lock", "a delete", "a quit"])
func whatIsHeardWhileTheSoundStarts(meets moment: String) async throws {
    let rig = try await Rig(holdingStart: true)
    try await rig.retriesAsked(1)
    rig.mic.allow(.granted)
    let starting = Task { await rig.recorder.microphoneAllowed() }
    try await waitUntil { rig.mic.isHoldingStart }
    hearsEarlierSpeech(rig.mic)

    switch moment {
    case "a pause":
        await rig.recorder.apply(RecordingState(paused: true, callMode: true))
    case "a lock":
        var locked = RecordingState(callMode: true)
        locked.isAway = true
        await rig.recorder.apply(locked)
    case "a delete": await rig.recorder.discardBuffered()
    case "a quit": await rig.recorder.stop()
    default: break
    }
    rig.mic.releaseStart()
    await starting.value
    if moment == "nothing" {
        try await waitUntil { !rig.handler.chunks.isEmpty }
    }
    try await rig.finish()

    if moment != "nothing" {
        #expect(rig.handler.chunks.isEmpty)
        #expect(await rig.recorder.statusLine().contains(", 0 clips saved"))
    }
    try await waitUntil { !rig.mic.isRunning }
}

@Test func aFailedStartAfterThePermissionIsTriedAgain() async throws {
    let rig = try await Rig()
    try await rig.retriesAsked(1)
    rig.mic.failStarts(1)
    rig.mic.allow(.granted)
    await rig.recorder.microphoneAllowed()
    try await rig.retriesAsked(2)
    #expect(rig.retries.asks == [30, 5])
    #expect(rig.mic.startCount == 1 && !rig.mic.isRunning)

    rig.retries.releaseOldest()
    try await waitUntil { rig.retries.ended == 1 }
    #expect(try await staysFalse { rig.mic.startCount > 1 })

    rig.retries.open()
    try await waitUntil { rig.mic.isRunning }
    #expect(rig.mic.startCount == 2)
    try await rig.finish()
}

@Test func aPauseWhileThePermissionStartsTheSoundSavesNothing() async throws {
    let rig = try await Rig()
    try await rig.retriesAsked(1)
    rig.mic.hangDeviceLookup()
    rig.mic.allow(.granted)
    let starting = Task { await rig.recorder.microphoneAllowed() }
    try await waitUntil { rig.mic.isLookingForDevice }

    await rig.recorder.apply(RecordingState(paused: true, callMode: true))
    rig.mic.finishDeviceLookup()
    await starting.value

    #expect(rig.mic.startCount == 0 && !rig.mic.isRunning)
    try await rig.finish()
}

@Test func aPermissionDuringAQuitStartsNothing() async throws {
    let rig = try await Rig()
    try await rig.retriesAsked(1)
    await rig.recorder.stop()

    rig.mic.allow(.granted)
    await rig.recorder.microphoneAllowed()

    #expect(rig.mic.startCount == 0 && !rig.system.isRunning)
    try await rig.finish()
}
