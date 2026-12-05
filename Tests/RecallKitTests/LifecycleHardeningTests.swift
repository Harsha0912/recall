import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

private let locked = SessionProbe(screenLocked: true, onConsole: true)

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
