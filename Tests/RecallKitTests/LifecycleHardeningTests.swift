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
