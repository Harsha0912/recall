import Foundation
import RecallCore
import RecallKit
import Testing

@MainActor
@Test func sleepStopsEverySourceAndWakeStartsThemAgain() async throws {
    let rig = try LifecycleRig()
    await rig.started()

    await rig.send(.sleep)
    #expect(await rig.source.count("stop") == 1)
    #expect(rig.coordinator.status.subsystems.capture == "asleep")
    #expect(rig.coordinator.status.subsystems.indexer == "asleep")

    await rig.send(.wake)
    #expect(await rig.source.count("start") == 2)
    #expect(rig.coordinator.status.subsystems.capture == "recording")
    #expect(rig.coordinator.status.lastTransition == "wake")
    await rig.finish()
}

@MainActor
@Test func aSecondWakeInARowIsIgnored() async throws {
    let rig = try LifecycleRig()
    await rig.started()

    await rig.send(.sleep)
    await rig.send(.wake)
    await rig.send(.wake)

    #expect(await rig.source.count("start") == 2)
    #expect(rig.coordinator.status.outcome == "ignored: already awake")
    await rig.finish()
}

@MainActor
@Test func aSecondSleepInARowIsIgnored() async throws {
    let rig = try LifecycleRig()
    await rig.started()

    await rig.send(.sleep)
    await rig.send(.sleep)

    #expect(await rig.source.count("stop") == 1)
    #expect(rig.coordinator.status.outcome == "ignored: already asleep")
    await rig.finish()
}

@MainActor
@Test func wakingIntoALockedScreenKeepsCaptureStoppedUntilUnlock() async throws {
    let rig = try LifecycleRig()
    await rig.started()

    await rig.send(.sleep)
    rig.system.seen = SessionProbe(screenLocked: true, onConsole: true, displayAsleep: false)
    await rig.send(.wake)

    #expect(await rig.source.lastApplied?.isAway == true)
    #expect(rig.coordinator.status.subsystems.capture == "away (screen locked)")
    #expect(rig.coordinator.status.subsystems.indexer == "away (screen locked)")

    rig.system.seen = .unlocked
    await rig.send(.unlock)
    #expect(await rig.source.lastApplied?.isAway == false)
    #expect(rig.coordinator.status.subsystems.capture == "recording")
    await rig.finish()
}

@MainActor
@Test func aLockThatArrivesWhileAsleepStillWinsAtWake() async throws {
    let rig = try LifecycleRig()
    await rig.started()

    await rig.send(.sleep)
    await rig.send(.lock)
    await rig.send(.wake)

    #expect(await rig.source.lastApplied?.isAway == true)
    #expect(rig.coordinator.status.away == ["screen locked"])
    await rig.finish()
}

@MainActor
@Test func lockingDuringACallTurnsCallModeOffAndSaysSo() async throws {
    let rig = try LifecycleRig { try $0.update { $0.callMode = true } }
    await rig.started()

    await rig.send(.lock)

    #expect(try rig.control.read().callMode == false)
    #expect(rig.coordinator.status.note == "call mode turned off because the screen locked")
    #expect(await rig.source.lastApplied?.isAway == true)

    await rig.send(.unlock)
    #expect(try rig.control.read().callMode == false)
    await rig.finish()
}

@MainActor
@Test func anotherUserTakingTheScreenAlsoEndsCallMode() async throws {
    let rig = try LifecycleRig { try $0.update { $0.callMode = true } }
    await rig.started()

    await rig.send(.sessionResign)

    #expect(try rig.control.read().callMode == false)
    #expect(rig.coordinator.status.away == ["another user is active"])
    await rig.finish()
}

@MainActor
@Test func aPauseTheUserChoseIsStillAPauseAfterWake() async throws {
    let rig = try LifecycleRig { try $0.update { $0.paused = true } }
    await rig.started()

    await rig.send(.sleep)
    await rig.send(.wake)

    #expect(await rig.source.lastApplied?.paused == true)
    #expect(rig.coordinator.status.subsystems.capture == "paused")
    #expect(rig.coordinator.status.subsystems.indexer == "running")
    await rig.finish()
}

@MainActor
@Test func resumingAfterAPauseShowsRecordingAgain() async throws {
    let rig = try LifecycleRig { try $0.update { $0.paused = true } }
    await rig.started()
    #expect(rig.coordinator.status.subsystems.capture == "paused")

    try rig.control.update { $0.paused = false }
    rig.coordinator.controlChanged()

    #expect(rig.coordinator.status.subsystems.capture == "recording")
    #expect(rig.coordinator.status.subsystems.audio.hasPrefix("mic on"))
    await rig.finish()
}

@MainActor
@Test func sleepWaitsForASegmentBeingWrittenBeforeLettingTheMacSleep() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.source.holdNextStop()
    let acknowledged = Signal()
    let acknowledge = SleepAcknowledgement { acknowledged.send() }

    rig.system.send(.sleep, acknowledge: acknowledge)
    await rig.source.waitUntilStopIsEntered()
    #expect(!acknowledge.isDone)

    await rig.source.releaseStop()
    await acknowledged.next()
    #expect(acknowledge.isDone)
    await rig.coordinator.idle()
    #expect(rig.coordinator.status.note == "every source stopped and saved before sleep")
    await rig.finish()
}

@MainActor
@Test func sleepGoesAheadAtTheDeadlineWhenASourceHangs() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.source.holdNextStop()
    let acknowledged = Signal()
    let acknowledge = SleepAcknowledgement { acknowledged.send() }

    rig.system.send(.sleep, acknowledge: acknowledge)
    await rig.source.waitUntilStopIsEntered()
    await rig.deadline.fire(LifecycleCoordinator.sleepDeadline)
    await acknowledged.next()

    #expect(acknowledge.isDone)
    #expect(rig.coordinator.status.note?.hasPrefix("sleep went ahead after 20 s") == true)
    await rig.source.releaseStop()
    await rig.finish()
}

@MainActor
@Test func displaySleepStopsTheScreenUntilTheDisplayWakes() async throws {
    let rig = try LifecycleRig()
    await rig.started()

    await rig.send(.displaySleep)
    #expect(await rig.source.lastApplied?.screenAway == true)
    #expect(rig.coordinator.status.subsystems.video == "away (display asleep)")
    #expect(rig.coordinator.status.subsystems.indexer == "running")

    await rig.send(.displayWake)
    #expect(await rig.source.lastApplied?.screenAway == false)
    #expect(rig.coordinator.status.subsystems.video == "recording")
    await rig.finish()
}

@MainActor
@Test func aMissedUnlockNoticeIsCaughtAfterTwoUnlockedProbes() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.send(.lock)
    rig.system.seen = .unlocked

    rig.coordinator.reconcile()
    #expect(rig.gate.isAway)
    rig.coordinator.reconcile()
    await rig.coordinator.idle()

    #expect(!rig.gate.isAway)
    #expect(await rig.source.lastApplied?.isAway == false)
    await rig.finish()
}

@MainActor
@Test func aMissedLockNoticeIsCaughtAtTheNextProbe() async throws {
    let rig = try LifecycleRig()
    await rig.started()

    rig.system.seen = SessionProbe(screenLocked: true, onConsole: true)
    rig.coordinator.reconcile()
    await rig.coordinator.idle()

    #expect(await rig.source.lastApplied?.isAway == true)
    #expect(
        rig.coordinator.status.note == "the screen was locked without a notice, so capture stopped"
    )
    await rig.finish()
}

@MainActor
@Test func powerChangesAreReportedWithoutTouchingCapture() async throws {
    let rig = try LifecycleRig()
    await rig.started()

    await rig.send(.powerBattery)

    #expect(rig.coordinator.status.power == "battery")
    #expect(await rig.source.count("stop") == 0)
    await rig.finish()
}

@MainActor
@Test func startingWhileAsleepWaitsForWake() async throws {
    let rig = try LifecycleRig()
    await rig.send(.sleep)

    await rig.started()
    #expect(await rig.source.count("start") == 0)

    await rig.send(.wake)
    #expect(await rig.source.count("start") == 1)
    await rig.finish()
}

@MainActor
@Test func stoppingBeforeSleepMeansWakeDoesNotRestart() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    rig.coordinator.stopSources()

    await rig.send(.sleep)
    await rig.send(.wake)

    #expect(await rig.source.count("start") == 1)
    #expect(rig.coordinator.status.subsystems.capture == "stopped")
    await rig.finish()
}

@MainActor
@Test func diskSpaceChangesReachRunningSourcesAndRecover() async throws {
    let rig = try LifecycleRig()
    await rig.started()

    rig.coordinator.setDiskSpace(.low)
    await rig.coordinator.idle()
    #expect(await rig.source.lastApplied?.recordsScreenPixels == false)
    #expect(rig.coordinator.status.subsystems.capture == "recording")
    #expect(rig.coordinator.status.subsystems.video == "paused (low disk)")

    rig.coordinator.setDiskSpace(.nearlyFull)
    await rig.coordinator.idle()
    #expect(await rig.source.lastApplied?.isStopped == true)
    #expect(rig.coordinator.status.note == DiskSpace.nearlyFull.note)
    #expect(rig.coordinator.status.subsystems.capture == "paused (disk almost full)")
    #expect(rig.coordinator.status.subsystems.video == "paused (disk almost full)")
    #expect(rig.coordinator.status.subsystems.audio == "paused (disk almost full)")

    rig.coordinator.setDiskSpace(.enough)
    await rig.coordinator.idle()
    #expect(await rig.source.lastApplied?.isStopped == false)
    #expect(await rig.source.lastApplied?.recordsScreenPixels == true)
    #expect(rig.coordinator.status.subsystems.video == "recording")
    await rig.finish()
}

@MainActor
@Test func sourcesStartingWhileTheDiskIsLowStartWithoutVideo() async throws {
    let rig = try LifecycleRig()
    rig.coordinator.setDiskSpace(.low)
    await rig.started()

    #expect(await rig.source.lastApplied?.recordsScreenPixels == false)
    #expect(await rig.source.lastApplied?.recordsScreen == true)
    await rig.finish()
}

@MainActor
@Test func freshDiskStateAppliesBeforeTheFirstSourceAtLaunchAndWake() async throws {
    let rig = try LifecycleRig()
    let coordinator = rig.coordinator
    func nextReading(_ level: DiskSpace) {
        coordinator.beforeStartingSources = { [weak coordinator] in
            await Task.yield()
            coordinator?.setDiskSpace(level)
        }
    }

    nextReading(.nearlyFull)
    await rig.started()
    #expect(await rig.source.count("recording") == 0)
    #expect(await rig.other.count("recording") == 0)
    #expect(coordinator.status.subsystems.capture == "paused (disk almost full)")

    await rig.send(.sleep)
    nextReading(.enough)
    await rig.send(.wake)
    #expect(await rig.source.lastApplied?.recordsScreenPixels == true)
    let before = await rig.source.count("recording")
    await rig.send(.sleep)
    nextReading(.nearlyFull)
    await rig.send(.wake)
    #expect(await rig.source.count("recording") == before)
    #expect(await rig.source.lastApplied?.isStopped == true)
    #expect(coordinator.status.subsystems.indexer == "running")
    await rig.finish()
}

@MainActor
@Test func stoppingDuringTheInitialDiskCheckCancelsTheStart() async throws {
    let rig = try LifecycleRig()
    let coordinator = rig.coordinator
    coordinator.beforeStartingSources = { [weak coordinator] in
        coordinator?.stopSources()
    }
    await rig.started()
    #expect(await rig.source.count("start") == 0)
    #expect(coordinator.status.subsystems.capture == "stopped")
    await rig.finish()
}

@MainActor
@Test func wakingDuringTheDiskCheckOnlyStartsSourcesOnce() async throws {
    let rig = try LifecycleRig()
    let coordinator = rig.coordinator
    coordinator.beforeStartingSources = { [weak coordinator] in
        coordinator?.beforeStartingSources = nil
        coordinator?.handle(.sleep)
        coordinator?.handle(.wake)
    }
    await rig.started()
    #expect(await rig.source.count("start") == 1)
    #expect(coordinator.status.subsystems.capture == "recording")
    await rig.finish()
}

@MainActor
@Test func diskRecoveryDuringAManualPauseDoesNotAnnounceRecording() async throws {
    let rig = try LifecycleRig { try $0.update { $0.paused = true } }
    rig.coordinator.setDiskSpace(.nearlyFull)
    await rig.started()
    rig.coordinator.setDiskSpace(.enough)
    await rig.coordinator.idle()
    #expect(rig.coordinator.status.note == "disk has room again")
    #expect(rig.coordinator.status.subsystems.capture == "paused")
    #expect(await rig.source.lastApplied?.isStopped == true)
    await rig.finish()
}
