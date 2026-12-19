import Foundation
import Testing

@testable import RecallKit

@MainActor
@Test func contextRangeSessionRequiresAwakeConsoleEvidenceEvenAfterCalibration() {
    let date = Date(timeIntervalSince1970: 100)
    let calibrated = LockCheckCalibration(build: "test", learnedAt: date)
    let missingKey = SessionProbe(onConsole: true, displayAsleep: false)
    for saved: LockCheckCalibration? in [nil, calibrated] {
        let store = MemoryLockCheckStore(saved)
        let check = LockCheck(store: store, builds: FakeBuild("test"), now: { date })
        @MainActor
        func evidence(_ probe: SessionProbe) -> LifecycleCoordinator.SessionEvidence {
            .init(probe, lockCheck: check)
        }
        #expect(evidence(.unlocked) == .confirmed)
        #expect(evidence(missingKey) == (saved == nil ? .needsCalibration : .confirmed))
        for probe in [
            SessionProbe.unknown,
            SessionProbe(screenLocked: true, onConsole: true, displayAsleep: false),
            SessionProbe(screenLocked: false, onConsole: true),
            SessionProbe(screenLocked: false, onConsole: true, displayAsleep: true),
            SessionProbe(screenLocked: false, onConsole: false, displayAsleep: false),
            SessionProbe(onConsole: false, displayAsleep: false),
            SessionProbe(displayAsleep: false),
        ] {
            #expect(evidence(probe) == .unavailable)
        }
        #expect(store.writes == 0)
    }
}
