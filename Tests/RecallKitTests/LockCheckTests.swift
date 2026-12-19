import Foundation
import RecallCore
import RecallKit
import Testing

private let lockedProbe = SessionProbe(screenLocked: true, onConsole: true, displayAsleep: false)
private let keyAbsent = SessionProbe(onConsole: true, displayAsleep: false)
private let learned = LockCheckCalibration(
    build: "25A100",
    learnedAt: Date(timeIntervalSince1970: 1_700_000_000)
)

@MainActor
private func probeTwice(_ rig: LifecycleRig) async {
    rig.coordinator.reconcile()
    rig.coordinator.reconcile()
    await rig.coordinator.idle()
}

@MainActor
@Test func anUncalibratedProbeNeverClearsALock() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    rig.system.seen = keyAbsent
    await rig.send(.lock)

    for _ in 0..<5 {
        rig.coordinator.reconcile()
    }
    await rig.coordinator.idle()

    #expect(rig.coordinator.status.away == ["screen locked"])
    #expect(rig.coordinator.status.lockCheck == "notices only")
    #expect(rig.lockStore.saved == nil)
    #expect(await rig.source.lastApplied?.isAway == true)
    await rig.finish()
}

@MainActor
@Test func theLockCheckIsConfirmedWhenTheKeyReadsLockedDuringALockNotice() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    #expect(rig.coordinator.status.lockCheck == "notices only")

    rig.system.seen = lockedProbe
    await rig.send(.lock)

    #expect(rig.lockStore.saved?.build == "25A100")
    #expect(rig.lockStore.saved?.learnedAt == Date(timeIntervalSince1970: 1_800_000_000))
    #expect(rig.coordinator.status.lockCheck == "confirmed on this macOS build (25A100)")
    await rig.finish()
}

@MainActor
@Test func aKeyThatTurnsLockedSoonAfterTheNoticeAlsoConfirmsTheLockCheck() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    rig.system.seen = keyAbsent
    await rig.send(.lock)
    #expect(rig.lockStore.saved == nil)

    rig.system.seen = lockedProbe
    rig.coordinator.reconcile()
    await rig.coordinator.idle()

    #expect(rig.lockStore.saved?.build == "25A100")
    await rig.finish()
}

@MainActor
@Test func aKeyLockedWithoutALockNoticeDoesNotConfirmTheLockCheck() async throws {
    let rig = try LifecycleRig()
    await rig.started()

    rig.system.seen = lockedProbe
    rig.coordinator.reconcile()
    await rig.coordinator.idle()

    #expect(rig.coordinator.status.away == ["screen locked"])
    #expect(rig.lockStore.saved == nil)
    await rig.finish()
}

@MainActor
@Test func afterConfirmationTwoProbesWithoutTheKeyClearAMissedUnlock() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    rig.system.seen = lockedProbe
    await rig.send(.lock)

    rig.system.seen = keyAbsent
    rig.coordinator.reconcile()
    await rig.coordinator.idle()
    #expect(rig.coordinator.status.away == ["screen locked"])
    rig.coordinator.reconcile()
    await rig.coordinator.idle()

    #expect(rig.coordinator.status.away.isEmpty)
    #expect(
        rig.coordinator.status.note
            == "the screen was unlocked without a notice, so capture resumed"
    )
    #expect(await rig.source.lastApplied?.isAway == false)
    await rig.finish()
}

@MainActor
@Test func aLockNoticeTheProbeDoesNotReadAsLockedRevokesTheLockCheck() async throws {
    let rig = try LifecycleRig(lockStore: MemoryLockCheckStore(learned))
    await rig.started()
    #expect(rig.coordinator.status.lockCheck == "confirmed on this macOS build (25A100)")

    rig.system.seen = keyAbsent
    await rig.send(.lock)
    #expect(rig.lockStore.saved == nil)
    #expect(rig.coordinator.status.lockCheck == "notices only")

    await probeTwice(rig)
    await probeTwice(rig)
    #expect(rig.coordinator.status.away == ["screen locked"])
    #expect(await rig.source.lastApplied?.isAway == true)
    await rig.finish()
}

@MainActor
@Test func aNewMacOSBuildResetsTheLockCheck() async throws {
    let rig = try LifecycleRig(
        lockStore: MemoryLockCheckStore(learned),
        builds: FakeBuild("25B200")
    )
    await rig.started()
    #expect(rig.lockStore.saved == nil)
    #expect(rig.coordinator.status.lockCheck == "notices only")

    rig.system.seen = lockedProbe
    await rig.send(.lock)
    #expect(rig.lockStore.saved?.build == "25B200")
    #expect(rig.coordinator.status.lockCheck == "confirmed on this macOS build (25B200)")
    await rig.finish()
}

@MainActor
@Test func aSavedConfirmationOnTheSameBuildIsKeptAcrossLaunches() async throws {
    let rig = try LifecycleRig(lockStore: MemoryLockCheckStore(learned))
    await rig.started()
    rig.system.seen = keyAbsent
    rig.coordinator.reconcile()
    await rig.coordinator.idle()

    #expect(rig.lockStore.saved == learned)
    #expect(rig.lockStore.writes == 0)
    await rig.finish()
}

@MainActor
@Test func aWakeWithNoLockResumesRecordingAtOnceBeforeConfirmation() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    await rig.send(.sleep)

    rig.system.seen = keyAbsent
    await rig.send(.wake)

    #expect(rig.coordinator.status.away.isEmpty)
    #expect(rig.coordinator.status.subsystems.capture == "recording")
    #expect(await rig.source.count("start") == 2)
    #expect(await rig.source.lastApplied?.isAway == false)
    await rig.finish()
}

@MainActor
@Test func aWakeWithNoLockResumesRecordingAtOnceAfterConfirmation() async throws {
    let rig = try LifecycleRig(lockStore: MemoryLockCheckStore(learned))
    await rig.started()
    await rig.send(.sleep)

    rig.system.seen = keyAbsent
    await rig.send(.wake)

    #expect(rig.coordinator.status.away.isEmpty)
    #expect(rig.coordinator.status.subsystems.capture == "recording")
    #expect(await rig.source.count("start") == 2)
    #expect(await rig.source.lastApplied?.isAway == false)
    await rig.finish()
}

@MainActor
@Test func aWakeAfterALockNoticeStaysStoppedEvenWhenTheKeyIsAbsent() async throws {
    let rig = try LifecycleRig(lockStore: MemoryLockCheckStore(learned))
    await rig.started()
    rig.system.seen = lockedProbe
    await rig.send(.lock)
    await rig.send(.sleep)

    rig.system.seen = keyAbsent
    await rig.send(.wake)

    #expect(rig.coordinator.status.away == ["screen locked"])
    #expect(await rig.source.lastApplied?.isAway == true)
    await rig.finish()
}

@MainActor
@Test func aWakeAfterALockNoticeStaysStoppedBeforeConfirmation() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    rig.system.seen = keyAbsent
    await rig.send(.lock)
    await rig.send(.sleep)
    await rig.send(.wake)
    await probeTwice(rig)

    #expect(rig.coordinator.status.away == ["screen locked"])
    #expect(await rig.source.lastApplied?.isAway == true)
    await rig.finish()
}

@Test func theLockCheckFileRoundTripsAndIsRemovedWhenRevoked() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-lock-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = FileLockCheckStore(dataDirectory: folder)
    #expect(store.read() == nil)

    store.write(learned)
    #expect(FileLockCheckStore(dataDirectory: folder).read() == learned)

    store.write(nil)
    #expect(store.read() == nil)
    #expect(
        !FileManager.default.fileExists(
            atPath: folder.appendingPathComponent(FileLockCheckStore.fileName).path
        )
    )
}

@MainActor
@Test func confirmedSessionRequiresCurrentAwakeEvidenceAndHonorsCalibration() async throws {
    let rig = try LifecycleRig()
    await rig.started()
    rig.system.seen = .unlocked
    #expect(rig.coordinator.confirmedSession)
    for probe in [
        SessionProbe.unknown, keyAbsent, lockedProbe,
        SessionProbe(screenLocked: false, onConsole: false, displayAsleep: false),
        SessionProbe(screenLocked: false, onConsole: true, displayAsleep: true),
    ] {
        rig.system.seen = probe
        #expect(!rig.coordinator.confirmedSession)
    }
    rig.system.seen = lockedProbe
    await rig.send(.lock)
    rig.system.seen = keyAbsent
    rig.coordinator.reconcile()
    #expect(!rig.coordinator.confirmedSession)
    rig.coordinator.reconcile()
    await rig.coordinator.idle()
    #expect(rig.coordinator.confirmedSession)
    rig.system.seen = .unknown
    #expect(!rig.coordinator.confirmedSession)
    await rig.finish()
    #expect(!rig.coordinator.confirmedSession)
}
