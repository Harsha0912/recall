import Foundation
import Testing

@testable import RecallKit

private typealias Transaction = UpdateTransaction
private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let now = start.addingTimeInterval(86_400)
private let originalID = UUID()
private let newID = UUID()

private func build(
    _ version: String,
    team: String = "team",
    permissions: String = "rights",
    schema: Int = 1,
    bundle: String = "recorder"
) -> UpdateBuild {
    UpdateBuild(
        version: version,
        revision: "revision-\(version)",
        digest: "digest-\(version)",
        bundleID: bundle,
        team: team,
        permissionIdentity: permissions,
        schema: schema
    )
}

private let old = build("1")
private let new = build("2")
private let segment = Transaction.Segment(build: old, start: start)

private func check(
    _ candidate: UpdateBuild = new,
    benchmark: UpdateCheck.Benchmark = .active(since: start)
) -> UpdateCheck {
    UpdateCheck(
        installed: old,
        candidate: candidate,
        approval: .init(installed: old, candidate: candidate),
        benchmark: benchmark
    )
}

private func observed(
    _ seconds: TimeInterval,
    installed: UpdateBuild? = new,
    alternate: UpdateBuild? = old,
    running: Transaction.Runtime = .stopped,
    safety: Transaction.Safety = .safe,
    schema: Int? = 1
) -> Transaction.Observation {
    Transaction.Observation(
        time: now.addingTimeInterval(seconds),
        safety: safety,
        verifiedInstalled: installed,
        verifiedAlternate: alternate,
        schema: schema,
        runtime: running
    )
}

private let original = Transaction.Runtime.running(build: old, launchID: originalID)
private let updated = Transaction.Runtime.running(build: new, launchID: newID)

private func begin() throws -> Transaction {
    try #require(
        Transaction(
            check: check(),
            trigger: .manual,
            segment: segment,
            observation: observed(0, installed: old, alternate: new, running: original)
        )
    )
}

private func launched() throws -> Transaction {
    var transaction = try begin()
    transaction.advance(
        observed(1, installed: old, alternate: new),
        stoppedAtLastCapture: now
    )
    transaction.advance(observed(2))
    transaction.advance(observed(4, running: updated))
    return transaction
}

private func proof(
    id: UUID = newID,
    capture: TimeInterval = 3,
    search: Bool = true,
    mcp: Bool = true
) -> Transaction.Health {
    .init(
        launchID: id,
        firstCapture: now.addingTimeInterval(capture),
        searchPassed: search,
        mcpPassed: mcp
    )
}

@Suite
struct UpdateTransactionTests {
    @Test func manualBypassesOnlyTheDailyCadence() {
        let recent = UpdateCheck.Trigger.daily(lastCheck: now.addingTimeInterval(-1))
        #expect(check().decision(at: now, trigger: recent) == .notDue)
        #expect(check().decision(at: now, trigger: .manual) == .eligible)
        #expect(check().decision(at: now, trigger: .daily(lastCheck: start)) == .eligible)
        for trigger in [UpdateCheck.Trigger.manual, .daily(lastCheck: nil)] {
            #expect(check().decision(at: now.addingTimeInterval(-1), trigger: trigger) == .baseline)
            #expect(check(benchmark: .unknown).decision(at: now, trigger: trigger) == .uncertain)
            #expect(check(old).decision(at: now, trigger: trigger) == .current)
        }
    }

    @Test func reviewMustCoverTheExactPairAndCannotOverrideCompatibility() {
        let substituted = UpdateCheck(
            installed: old,
            candidate: build("3"),
            approval: check().approval,
            benchmark: .inactive
        )
        #expect(substituted.decision(at: now, trigger: .manual) == .unreviewed)
        for candidate in [
            build("2", team: "other"), build("2", permissions: "changed"),
            build("2", schema: 2), build("2", bundle: "other"),
        ] {
            #expect(check(candidate).decision(at: now, trigger: .manual) == .incompatible)
        }
        #expect(check(build("2", team: "")).decision(at: now, trigger: .manual) == .uncertain)
    }

    @Test func noStopWithoutSafeCaptureAndBothVerifiedSignatures() {
        for snapshot in [
            observed(0, installed: old, alternate: nil, running: original),
            observed(0, installed: nil, alternate: new, running: original),
            observed(0, installed: old, alternate: new, running: .unknown),
            observed(0, installed: old, alternate: new, running: original, safety: .call),
            observed(0, installed: old, alternate: new, running: original, safety: .unsafeCapture),
            observed(0, installed: old, alternate: new, running: original, safety: .uncertain),
        ] {
            let transaction = Transaction(
                check: check(),
                trigger: .manual,
                segment: segment,
                observation: snapshot
            )
            #expect(transaction == nil)
        }
    }

    @Test func onlyFreshProofClosesTheGapAndStartsANewSegment() throws {
        var transaction = try launched()
        transaction.advance(observed(5, running: updated), health: proof())
        guard case .updated(let change) = transaction.step else {
            Issue.record("Missing verified update")
            return
        }
        #expect(change.previous == segment)
        #expect(change.next == .init(build: new, start: now.addingTimeInterval(3)))
        #expect(change.captureGap == 3)
        #expect(change.containsPreviousInterval(from: start, to: now))
        #expect(!change.containsPreviousInterval(from: start, to: now.addingTimeInterval(4)))
        transaction.advance(observed(6, running: .unknown))
        #expect(transaction.step == .updated(change))
    }

    @Test func interruptedExchangeRequiresBothIdentitiesAndVerifiedExit() throws {
        var transaction = try begin()
        transaction.advance(
            observed(1, installed: old, alternate: new),
            stoppedAtLastCapture: now
        )
        #expect(transaction.step == .exchange)
        let journal = try JSONEncoder().encode(transaction)
        for snapshot in [
            observed(2, installed: nil), observed(2, alternate: nil),
            observed(2, installed: old, alternate: new), observed(2, running: .unknown),
            observed(2, running: original), observed(2, safety: .call), observed(2, schema: 2),
            observed(0),
        ] {
            var resumed = try JSONDecoder().decode(Transaction.self, from: journal)
            resumed.advance(snapshot)
            #expect(resumed.step == .needsAttention)
        }
        var resumed = try JSONDecoder().decode(Transaction.self, from: journal)
        resumed.advance(observed(2))
        #expect(resumed.step == .launch)
    }

    @Test func interruptedLaunchWithNoProofCannotRestoreEvenWhenRollbackIsSafe() throws {
        var transaction = try begin()
        transaction.advance(
            observed(1, installed: old, alternate: new),
            stoppedAtLastCapture: now
        )
        transaction.advance(observed(2))
        #expect(transaction.step == .launch)
        transaction.advance(observed(3), rollbackSafe: true)
        #expect(transaction.step == .needsAttention)
    }

    @Test func rejectedSpawnRequiresVerifiedStoppedCandidateAndSafeRecovery() throws {
        var pending = try begin()
        pending.advance(observed(1, installed: old, alternate: new), stoppedAtLastCapture: now)
        pending.advance(observed(2))
        try #require(pending.step == .launch)

        for status in [
            observed(3, running: .unknown), observed(3, running: updated),
            observed(3, installed: nil), observed(3, alternate: nil),
            observed(3, installed: old, alternate: new), observed(3, schema: 2),
            observed(3, safety: .call), observed(1),
        ] {
            var rejected = pending
            rejected.advance(status, launchFailure: .notStarted, rollbackSafe: true)
            #expect(rejected.step == .needsAttention)
        }
        var contradictory = pending
        contradictory.advance(
            observed(3),
            health: proof(),
            launchFailure: .notStarted,
            rollbackSafe: true
        )
        #expect(contradictory.step == .needsAttention)
        var unsafe = pending
        unsafe.advance(observed(3), launchFailure: .notStarted)
        #expect(unsafe.step == .needsAttention)
        var late = try launched()
        late.advance(observed(5), launchFailure: .notStarted, rollbackSafe: true)
        #expect(late.step == .needsAttention)

        pending.advance(observed(3), launchFailure: .notStarted, rollbackSafe: true)
        try #require(pending.step == .restore)
        pending.advance(observed(4, installed: old, alternate: new))
        try #require(pending.step == .relaunch)
        let id = UUID()
        let recovered = Transaction.Runtime.running(build: old, launchID: id)
        pending.advance(observed(5, installed: old, alternate: new, running: recovered))
        try #require(pending.step == .verifyRecovery)
        pending.advance(
            observed(7, installed: old, alternate: new, running: recovered),
            health: proof(id: id, capture: 6)
        )
        guard case .rolledBack(let change) = pending.step else {
            Issue.record("The original build did not recover")
            return
        }
        #expect(change.previous == segment)
        #expect(change.candidate == new)
        #expect(change.next.build == old)
        #expect(change.captureGap == 6)
    }

    @Test func buildMetadataHasABoundedUTF8SizeBeforeAnyStop() {
        let oversized = String(repeating: "é", count: 257)
        for candidate in [
            build(oversized), build("2", team: oversized),
            build("2", permissions: oversized), build("2", bundle: oversized),
        ] {
            #expect(check(candidate).decision(at: now, trigger: .manual) == .uncertain)
        }
    }

    @Test func uncertainRestartNeverAuthorizesRollback() throws {
        for health: Transaction.Health? in [nil, proof(id: originalID), proof(capture: 1)] {
            var transaction = try launched()
            transaction.advance(observed(5, running: updated), health: health, rollbackSafe: true)
            #expect(transaction.step == .needsAttention)
        }
        var failed = try launched()
        let noCapture = Transaction.Health(
            launchID: newID,
            firstCapture: nil,
            searchPassed: true,
            mcpPassed: true
        )
        failed.advance(observed(5, running: updated), health: noCapture, rollbackSafe: true)
        #expect(failed.step == .stopForRollback)
        failed.advance(observed(6), rollbackSafe: false)
        #expect(failed.step == .needsAttention)
    }

    @Test func failedHealthNeedsExplicitRollbackSafety() throws {
        for health: Transaction.Health? in [
            nil, proof(id: originalID), proof(capture: 1), proof(capture: 6),
            proof(search: false), proof(mcp: false),
        ] {
            var transaction = try launched()
            transaction.advance(observed(5, running: updated), health: health)
            #expect(transaction.step == .needsAttention)
        }
        var changed = try launched()
        changed.advance(observed(5, running: updated, schema: 2), rollbackSafe: true)
        #expect(changed.step == .needsAttention)
    }

    @Test func rollbackAlsoRequiresAHealthyRestartAndCreatesASeparateSegment() throws {
        var transaction = try launched()
        transaction.advance(
            observed(5, running: updated),
            health: proof(search: false),
            rollbackSafe: true
        )
        #expect(transaction.step == .stopForRollback)
        transaction.advance(observed(6), rollbackSafe: true)
        #expect(transaction.step == .restore)
        transaction.advance(observed(7, installed: old, alternate: new))
        let recoveryID = UUID()
        let recovered = Transaction.Runtime.running(build: old, launchID: recoveryID)
        transaction.advance(observed(8, installed: old, alternate: new, running: recovered))
        let snapshot = observed(10, installed: old, alternate: new, running: recovered)
        var failed = transaction
        failed.advance(snapshot, health: proof(id: recoveryID, capture: 9, mcp: false))
        #expect(failed.step == .needsAttention)
        transaction.advance(snapshot, health: proof(id: recoveryID, capture: 9))
        guard case .rolledBack(let change) = transaction.step else {
            Issue.record("Missing verified rollback")
            return
        }
        #expect(change.previous == segment)
        #expect(change.next == .init(build: old, start: now.addingTimeInterval(9)))
        #expect(change.captureGap == 9)
    }
}
