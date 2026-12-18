import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private func makeRecorder(
    mic: FakeAudioInput,
    handler: CollectingHandler = CollectingHandler()
) throws -> AudioRecorder {
    let context = try makeTestContext()
    return AudioRecorder(
        context: context,
        chunkHandler: handler,
        inputs: [.mic: mic],
        options: AudioRecorderOptions(streams: [.mic]),
        timing: .fast,
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false
    )
}

@Test func aMissingPermissionIsReportedAndCheckedCalmly() async throws {
    let mic = FakeAudioInput(permission: .missing("Microphone"))
    let recorder = try makeRecorder(mic: mic)

    let started = Date()
    try await recorder.start()
    #expect(await eventually { mic.permissionChecks >= 3 })
    let seconds = Date().timeIntervalSince(started)

    #expect(await recorder.statusLine() == "mic needs Microphone permission, 0 clips saved")
    #expect(mic.startCount == 0)
    #expect(Double(mic.permissionChecks) <= seconds / 0.1 + 1)
    await recorder.stop()
}

@Test func aMicrophoneInUseIsRetriedWithGrowingWaits() async throws {
    let mic = FakeAudioInput(failingStarts: 3)
    let recorder = try makeRecorder(mic: mic)

    try await recorder.start()
    #expect(await recorder.statusLine().hasPrefix("mic waiting to retry"))

    #expect(await eventually { await recorder.statusLine() == "mic recording, 0 clips saved" })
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

    #expect(await eventually { await recorder.statusLine() == "mic recording, 1 clip saved" })
    #expect(mic.startCount == 2)
    await recorder.stop()
}

@Test func aDeviceChangeDuringStartIsNotLost() async throws {
    let mic = FakeAudioInput(stoppingStarts: 1)
    let recorder = try makeRecorder(mic: mic)

    try await recorder.start()

    #expect(await eventually { mic.startCount == 2 })
    #expect(await eventually { await recorder.statusLine() == "mic recording, 0 clips saved" })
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
    let mic = FakeAudioInput(stopDelay: .milliseconds(300))
    let recorder = try makeRecorder(mic: mic)
    try await recorder.start()
    #expect(await eventually { await recorder.statusLine() == "mic recording, 0 clips saved" })

    mic.interrupt()
    try await Task.sleep(for: .milliseconds(50))
    await recorder.apply(RecordingState(paused: true))
    try await Task.sleep(for: .milliseconds(600))

    #expect(await recorder.statusLine() == "mic off, 0 clips saved")
    #expect(mic.startCount == 1)
    await recorder.stop()
}

@Test func pausingDuringADeviceChangeStopThrowsTheOpenChunkAway() async throws {
    let mic = FakeAudioInput(stopDelay: .milliseconds(300))
    let recorder = try makeRecorder(mic: mic)
    try await recorder.start()
    #expect(await eventually { await recorder.statusLine() == "mic recording, 0 clips saved" })
    mic.push(TestAudio.syllables(seconds: 6), startingAt: Date())

    mic.interrupt()
    try await Task.sleep(for: .milliseconds(50))
    await recorder.apply(RecordingState(paused: true))
    try await Task.sleep(for: .milliseconds(600))

    #expect(await recorder.statusLine() == "mic off, 0 clips saved")
    await recorder.stop()
}

@Test func aLockAfterPauseAndResumeDuringADeviceChangeStopStillThrowsTheChunkAway() async throws {
    let mic = FakeAudioInput(stopDelay: .milliseconds(300))
    let recorder = try makeRecorder(mic: mic)
    try await recorder.start()
    #expect(await eventually { await recorder.statusLine() == "mic recording, 0 clips saved" })
    mic.push(TestAudio.syllables(seconds: 6), startingAt: Date())

    mic.interrupt()
    try await Task.sleep(for: .milliseconds(50))
    await recorder.apply(RecordingState(paused: true))
    await recorder.apply(RecordingState(paused: false))
    var away = RecordingState()
    away.isAway = true
    await recorder.apply(away)
    try await Task.sleep(for: .milliseconds(600))

    #expect(await recorder.statusLine() == "mic off, 0 clips saved")
    await recorder.stop()
}

@Test func audioAfterAPauseAndResumeDuringAStartIsKept() async throws {
    let mic = FakeAudioInput(stoppingStarts: 1, holdingStoppingStarts: true)
    let handler = CollectingHandler()
    let recorder = try makeRecorder(mic: mic, handler: handler)
    let starting = Task { try await recorder.start() }
    defer { mic.releaseStart() }
    try #require(await eventually(within: 5) { mic.isHoldingStart })
    await recorder.apply(RecordingState(paused: true))
    await recorder.apply(RecordingState(paused: false))
    try await Task.sleep(for: .milliseconds(10))
    mic.push(TestAudio.syllables(seconds: 3), startingAt: Date())
    #expect(mic.startCount == 1)
    #expect(mic.isHoldingStart)
    mic.releaseStart()
    try await starting.value

    #expect(await eventually(within: 5) { handler.chunks.count == 1 })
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
    try #require(await eventually(within: 5) { mic.isHoldingStart })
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
