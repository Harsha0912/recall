import Foundation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import RecallStorage
import Testing

private let locked = SessionProbe(screenLocked: true, onConsole: true, displayAsleep: false)

@MainActor
@Test func anUnknownProbeNeverClearsALock() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.send(.lock)
    await rig.send(.sessionResign)

    rig.system.seen = .unknown
    for _ in 0..<5 {
        rig.coordinator.reconcile()
    }
    await rig.coordinator.idle()

    #expect(rig.coordinator.status.away == ["screen locked", "another user is active"])
    #expect(await rig.source.lastApplied?.isAway == true)
    await rig.finish()
}

@MainActor
@Test func aLockFoundByTheProbeAtWakeEndsCallMode() async throws {
    let rig = try LifecycleRig { try $0.update { $0.callMode = true } }
    await rig.started()

    await rig.send(.sleep)
    rig.system.seen = locked
    await rig.send(.wake)

    #expect(try rig.control.read().callMode == false)
    #expect(rig.coordinator.status.note?.contains("call mode turned off") == true)
    #expect(await rig.source.lastApplied?.recordsSystemAudio == false)
    await rig.finish()
}

@MainActor
@Test func aLockFoundByThePeriodicProbeEndsCallMode() async throws {
    let rig = try LifecycleRig { try $0.update { $0.callMode = true } }
    await rig.started()

    rig.system.seen = SessionProbe(screenLocked: false, onConsole: false)
    rig.coordinator.reconcile()
    await rig.coordinator.idle()

    #expect(try rig.control.read().callMode == false)
    #expect(rig.coordinator.status.note?.contains("call mode turned off") == true)
    #expect(rig.coordinator.status.away == ["another user is active"])
    await rig.finish()
}

@MainActor
@Test func displaySleepKeepsTheMicrophoneAndSystemAudioGoing() async throws {
    let rig = try LifecycleRig { try $0.update { $0.callMode = true } }
    await rig.started()

    await rig.send(.displaySleep)

    let applied = try #require(await rig.source.lastApplied)
    #expect(!applied.isStopped)
    #expect(applied.recordsSystemAudio)
    #expect(!applied.recordsScreenPixels)
    #expect(try rig.control.read().callMode)
    #expect(rig.coordinator.status.subsystems.capture == "away (display asleep)")
    #expect(rig.coordinator.status.subsystems.video == "away (display asleep)")
    #expect(rig.coordinator.status.subsystems.audio == "mic on, system audio on")
    await rig.finish()
}

@MainActor
@Test func aBriefResumeAtDisplayWakeCannotHideTheNextPause() async throws {
    let rig = try LifecycleRig { try $0.write(RecordingState(paused: true)) }
    await rig.started()
    await rig.send(.displaySleep)

    try rig.control.write(RecordingState())
    await rig.send(.displayWake)
    #expect(await rig.source.lastApplied?.recordsScreen == true)
    try rig.control.write(RecordingState(paused: true))

    try await waitUntil { @Sendable [source = rig.source] in
        await source.lastApplied?.paused == true
    }
    #expect(await rig.source.lastApplied?.paused == true)
    await rig.finish()
}

@MainActor
@Test func aLockWhileTheDisplaySleepsStopsAudioToo() async throws {
    let rig = try LifecycleRig { try $0.update { $0.callMode = true } }
    await rig.started()
    await rig.send(.displaySleep)

    await rig.send(.lock)

    #expect(await rig.source.lastApplied?.isStopped == true)
    #expect(try rig.control.read().callMode == false)
    #expect(rig.coordinator.status.subsystems.audio == "away (screen locked, display asleep)")
    await rig.finish()
}

@MainActor
@Test func wakeWhileTheStopIsStillRunningSaysStartingUntilTheSourcesStart() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.source.holdNextStop()

    rig.system.send(.sleep)
    await rig.source.waitUntilStopIsEntered()
    rig.system.send(.wake)

    #expect(rig.coordinator.status.subsystems.capture == "starting")
    #expect(await rig.source.count("start") == 1)

    await rig.source.releaseStop()
    await rig.coordinator.idle()
    #expect(await rig.source.count("start") == 2)
    #expect(rig.coordinator.status.subsystems.capture == "recording")
    await rig.finish()
}

@MainActor
@Test func aHungStopThenWakeStillStartsTheRestAndLaterSleepsDoNotWait() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.other.holdNextStop()
    let acknowledged = Signal()
    let acknowledge = SleepAcknowledgement { acknowledged.send() }

    rig.system.send(.sleep, acknowledge: acknowledge)
    await rig.other.waitUntilStopIsEntered()
    await rig.deadline.fire(LiveSources.stopTimeout)
    await acknowledged.next()
    #expect(rig.coordinator.status.note?.contains("Other") == true)

    await rig.send(.wake)
    #expect(await rig.source.count("start") == 2)
    #expect(await rig.source.count("stop") == 1)
    #expect(await rig.other.count("start") == 1)
    #expect(rig.coordinator.status.subsystems.capture == "recording")
    #expect(rig.coordinator.status.stillStopping == ["Other"])

    let again = Signal()
    let second = SleepAcknowledgement { again.send() }
    rig.system.send(.sleep, acknowledge: second)
    await again.next()
    #expect(await rig.other.count("stop") == 1)
    #expect(await rig.source.count("stop") == 2)

    await rig.other.releaseStop()
    await rig.coordinator.sources?.lateStopsFinished()
    await rig.send(.wake)
    #expect(await rig.other.count("start") == 2)
    #expect(rig.coordinator.status.stillStopping == nil)
    await rig.finish()
}

@Test func aDeniedKeychainPromptIsNotRetried() async {
    let waits = WaitLog()
    let retry = StartupRetry(delays: [2, 4]) { await waits.add($0) }

    await #expect(throws: StorageError.self) {
        try await retry.run { _ async throws -> String in
            throw StorageError.keychain(status: -25293)
        }
    }
    #expect(await waits.values.isEmpty)
}

@Test func testHooksAreRefusedOnTheDefaultFolderSpelledInAnotherCase() throws {
    let parent = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-hooks-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: parent) }
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let caseSensitive =
        try parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        .volumeSupportsCaseSensitiveNames ?? true
    let hooks = [
        "RECALL_TEST_HOOKS": "1", "RECALL_KEYCHAIN_SERVICE": "io.github.harsha0912.recall.verify",
    ]
    let standard = parent.appendingPathComponent("Recall")
    let shouted = parent.appendingPathComponent("RECALL")

    let before = TestHooks.refusal(
        environment: hooks,
        dataDirectory: shouted,
        defaultDirectory: standard
    )
    try FileManager.default.createDirectory(at: standard, withIntermediateDirectories: true)
    let after = TestHooks.refusal(
        environment: hooks,
        dataDirectory: shouted,
        defaultDirectory: standard
    )

    #expect((before != nil) == !caseSensitive)
    #expect((after != nil) == !caseSensitive)
}

@MainActor
@Test func aDarkWakeKeepsEverySourceStoppedUntilTheDisplayWakes() async throws {
    let rig = try LifecycleRig { try $0.update { $0.callMode = true } }
    await rig.started()
    await rig.send(.sleep)

    rig.system.seen = SessionProbe(screenLocked: false, onConsole: true, displayAsleep: true)
    await rig.send(.wake)

    #expect(await rig.source.lastApplied?.isStopped == true)
    #expect(rig.coordinator.status.away == ["awake without the display"])
    #expect(rig.coordinator.status.subsystems.audio == "away (awake without the display)")
    #expect(rig.coordinator.status.subsystems.indexer == "away (awake without the display)")

    rig.system.seen = .unlocked
    await rig.send(.displayWake)
    #expect(await rig.source.lastApplied?.isStopped == false)
    #expect(await rig.source.lastApplied?.recordsSystemAudio == true)
    await rig.finish()
}

@MainActor
@Test func aWakeThatCannotReadTheDisplayFailsTowardNotCapturing() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.send(.sleep)

    rig.system.seen = .unknown
    await rig.send(.wake)
    #expect(await rig.source.lastApplied?.isStopped == true)

    rig.coordinator.reconcile()
    await rig.coordinator.idle()
    #expect(await rig.source.lastApplied?.isStopped == true)

    rig.system.seen = .unlocked
    rig.coordinator.reconcile()
    await rig.coordinator.idle()
    #expect(await rig.source.lastApplied?.isStopped == false)
    #expect(rig.coordinator.status.away.isEmpty)
    await rig.finish()
}

@MainActor
@Test func anUnlockNoticeWhileAsleepDoesNotOpenALockedScreen() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.send(.lock)
    await rig.send(.sleep)

    rig.system.seen = locked
    await rig.send(.unlock)
    rig.system.seen = .unknown
    await rig.send(.wake)

    #expect(rig.coordinator.status.away.contains("screen locked"))
    #expect(await rig.source.lastApplied?.isAway == true)
    await rig.finish()
}

@MainActor
@Test func anUnlockNoticeTheProbeContradictsKeepsCaptureStopped() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.send(.lock)

    rig.system.seen = locked
    await rig.send(.unlock)
    #expect(rig.coordinator.status.away == ["screen locked"])
    rig.coordinator.reconcile()
    await rig.coordinator.idle()
    #expect(await rig.source.lastApplied?.isAway == true)

    rig.system.seen = SessionProbe(onConsole: true, displayAsleep: false)
    rig.coordinator.reconcile()
    await rig.coordinator.idle()
    #expect(rig.coordinator.status.away.isEmpty)
    #expect(await rig.source.lastApplied?.isAway == false)
    await rig.finish()
}

@MainActor
@Test func aLockDuringTheWakeRestartReachesEverySourceBeforeTheNextStarts() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.send(.sleep)
    await rig.source.holdNextStart()
    await rig.other.holdNextStart()

    rig.system.send(.wake)
    await rig.source.waitUntilStartIsEntered()
    rig.system.send(.lock)
    await rig.source.releaseStart()
    await rig.other.waitUntilStartIsEntered()

    #expect(await rig.source.lastApplied?.isAway == true)

    await rig.other.releaseStart()
    await rig.coordinator.idle()
    #expect(await rig.other.lastApplied?.isAway == true)
    #expect(rig.coordinator.status.subsystems.capture == "away (screen locked)")
    await rig.finish()
}
