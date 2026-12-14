import CryptoKit
import Darwin
import Foundation
import Testing

@testable import RecallKit

private typealias Tx = UpdateTransaction
private typealias Failure = UpdateJournal.Failure

private final class Runtime {
    let original = UUID()
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    var process: Tx.Runtime = .stopped
    var firstCapture: Date?
    var safety = Tx.Safety.safe
    var recoverable = true
    var exchanges = 0
    var launches = 0
    var interruptExchange = false
    var interruptLaunch = false
    var failLaunch = false
    var beforeSpawnFailure = false
    var competing: (() throws -> Void)?
}

private func withHost(
    confirm: Bool = true,
    benchmark: Bool = true,
    trigger: UpdateCadence.Trigger = .manual,
    _ body: (UpdateHost, Runtime, UUID) throws -> Void
) throws {
    try staged { installed in
        try staged { alternate in
            var candidate = alternate
            candidate.info["RecallRevision"] = String(repeating: "b", count: 40)
            try candidate.save()
            let directory = installed.root.deletingLastPathComponent().appendingPathComponent(
                "state"
            )
            try #require(mkdir(directory.path, 0o700) == 0)
            let runtime = Runtime()
            let key = SymmetricKey(size: .bits256)
            let signer = Curve25519.Signing.PrivateKey()
            let gate = UpdateAssessment(
                channel: "trial",
                publicKey: signer.publicKey,
                identity: UpdateIdentity(check: signed)
            )
            let old = try gate.identity.inspect(bundle: installed.root)
            let new = try gate.identity.inspect(bundle: candidate.root)
            let start = runtime.time.addingTimeInterval(-86_400)
            runtime.process = .running(build: old, launchID: runtime.original)
            let coordinator = UpdateCoordinator(
                directory: directory,
                key: key,
                assessment: gate,
                now: { runtime.time },
                observe: {
                    .init(
                        benchmark: benchmark ? .active(since: start) : .inactive,
                        paused: false,
                        safety: runtime.safety,
                        schema: old.schema,
                        runtime: runtime.process
                    )
                }
            )
            try UpdateCadenceHistory(directory: directory, key: key, assessment: gate).bootstrap(
                at: start
            )
            let seconds = Int64(runtime.time.timeIntervalSince1970)
            let payload = UpdateAssessment.Review(
                channel: gate.channel,
                installed: old,
                candidate: new,
                installedSequence: 1,
                candidateSequence: 2,
                issuedAt: seconds,
                expiresAt: seconds + 60
            )
            let review = try UpdateAssessment.SignedReview(
                payload: payload,
                signature: signer.signature(for: payload.signingBytes())
            )
            let result = try coordinator.prepare(
                trigger,
                from: .bootstrap(
                    history: .init(installedSequence: 1, highWater: 1, lastObserved: start),
                    launchID: runtime.original
                ),
                installed: installed.root,
                candidate: candidate.root,
                review: review,
                segment: .init(build: old, start: start)
            )
            guard case .reserved(let token, _) = result else {
                Issue.record("Expected a signed reservation")
                return
            }
            let stopID: UUID
            if confirm {
                stopID = try coordinator.verifyBeforeStop(
                    expected: token,
                    installed: installed.root,
                    candidate: candidate.root
                ).id
            } else {
                stopID = token
            }
            runtime.process = .stopped
            let host = UpdateHost(
                coordinator: coordinator,
                installed: installed.root,
                candidate: candidate.root,
                exchange: {
                    try runtime.competing?()
                    try #require(
                        renamex_np(installed.root.path, candidate.root.path, UInt32(RENAME_SWAP))
                            == 0
                    )
                    runtime.exchanges += 1
                    if runtime.interruptExchange { throw Failure.unavailable }
                },
                launch: { build, attempt in
                    runtime.launches += 1
                    if runtime.beforeSpawnFailure {
                        throw Tx.LaunchFailure.notStarted
                    }
                    if runtime.failLaunch { throw Failure.unavailable }
                    runtime.process = .running(build: build, launchID: attempt)
                    if runtime.interruptLaunch { throw Failure.unavailable }
                },
                stopForRollback: { _ in throw Failure.ineligible },
                health: { id in
                    .init(
                        launchID: id,
                        firstCapture: runtime.firstCapture ?? runtime.time,
                        searchPassed: true,
                        mcpPassed: true
                    )
                },
                rollbackSafe: { _ in runtime.recoverable }
            )
            try body(host, runtime, stopID)
        }
    }
}

private func checkpoint(_ host: UpdateHost) throws -> UpdateJournal.Checkpoint {
    let coordinator = host.coordinator
    let journal = UpdateJournal(
        directory: coordinator.directory,
        key: coordinator.key,
        assessment: coordinator.assessment
    )
    return try #require(try journal.current())
}

struct UpdateHostTests {
    @Test func reservationAloneCannotCertifyAnUnrelatedExit() throws {
        try withHost(confirm: false) { host, runtime, id in
            #expect(throws: Failure.ineligible) {
                try host.advance(
                    expected: id,
                    lastCapture: runtime.time,
                    stoppedLaunch: runtime.original
                )
            }
            try #require(try checkpoint(host).id == id)
            #expect(runtime.exchanges == 0 && runtime.launches == 0)
        }
    }

    @Test func finalCaptureMustMatchConfirmedLaunch() throws {
        try withHost { host, runtime, id in
            #expect(throws: Failure.ineligible) {
                try host.advance(expected: id, lastCapture: runtime.time, stoppedLaunch: UUID())
            }
            #expect(throws: Failure.ineligible) {
                try host.advance(expected: id, lastCapture: runtime.time)
            }
            try #require(try checkpoint(host).id == id)
            #expect(runtime.exchanges == 0 && runtime.launches == 0)
        }
    }

    @Test func completedEffectsAreObservedInsteadOfRepeatedAfterInterruption() throws {
        try withHost { host, runtime, id in
            let swap = try host.advance(
                expected: id,
                lastCapture: runtime.time,
                stoppedLaunch: runtime.original
            )
            #expect(throws: Failure.conflict) { try host.advance(expected: id) }
            runtime.competing = {
                #expect(throws: UpdateCadence.Failure.busy) { try host.advance(expected: swap.id) }
            }
            defer { runtime.competing = nil }
            runtime.interruptExchange = true
            #expect(throws: Failure.unavailable) { try host.advance(expected: swap.id) }
            let launch = try host.advance(expected: swap.id)
            try #require(launch.transaction.step == .launch && runtime.exchanges == 1)
            runtime.time.addTimeInterval(10)
            runtime.interruptLaunch = true
            #expect(throws: Failure.unavailable) { try host.advance(expected: launch.id) }
            let attempt = try checkpoint(host)
            try #require(attempt.launchIntent == true && attempt.id != launch.id)
            #expect(attempt.transaction.lastObservation == runtime.time)
            #expect(throws: Failure.conflict) { try host.advance(expected: launch.id) }
            runtime.time.addTimeInterval(-1)
            #expect(throws: Failure.ineligible) { try host.advance(expected: attempt.id) }
            try #require(try checkpoint(host).id == attempt.id)
            runtime.time.addTimeInterval(1)
            let verify = try host.advance(expected: attempt.id)
            try #require(verify.transaction.step == .verify && runtime.launches == 1)
            let done = try host.advance(expected: verify.id)
            #expect(done.completed.count == 1 && done.sequence?.installed == 2)
        }
    }

    @Test(arguments: [false, true])
    func interruptedLaunchCannotSpawnAgainAfterProcessDisappears(unknown: Bool) throws {
        try withHost { host, runtime, id in
            let exchange = try host.advance(
                expected: id,
                lastCapture: runtime.time,
                stoppedLaunch: runtime.original
            )
            let launch = try host.advance(expected: exchange.id)
            runtime.interruptLaunch = true
            #expect(throws: Failure.unavailable) { try host.advance(expected: launch.id) }
            let attempt = try checkpoint(host)
            try #require(attempt.launchIntent == true && attempt.id != launch.id)
            runtime.interruptLaunch = false
            runtime.process = unknown ? .unknown : .stopped
            runtime.time.addTimeInterval(70)
            let blocked = try host.advance(expected: attempt.id)
            #expect(blocked.transaction.step == .needsAttention)
            #expect(runtime.launches == 1 && runtime.exchanges == 1)
            #expect(blocked.completed.isEmpty)
        }
    }

    @Test(arguments: [false, true], [-1, 0, 1, 3, 4])
    func captureMustFallBetweenLaunchIntentAndHealth(recovery: Bool, offset: Int) throws {
        let trigger: UpdateCadence.Trigger = recovery ? .daily : .manual
        try withHost(benchmark: recovery, trigger: trigger) { host, runtime, id in
            let last = runtime.time
            let exchange = try host.advance(
                expected: id,
                lastCapture: last,
                stoppedLaunch: runtime.original
            )
            runtime.time.addTimeInterval(2)
            var launch = try host.advance(expected: exchange.id)
            if recovery {
                runtime.beforeSpawnFailure = true
                let restore = try host.advance(expected: launch.id)
                try #require(restore.transaction.step == .restore)
                runtime.beforeSpawnFailure = false
                launch = try host.advance(expected: restore.id)
                try #require(launch.transaction.step == .relaunch)
            }
            runtime.time.addTimeInterval(10)
            let capture = runtime.time.addingTimeInterval(TimeInterval(offset))
            let verify = try host.advance(expected: launch.id)
            try #require(verify.transaction.step == (recovery ? .verifyRecovery : .verify))
            runtime.firstCapture = capture
            runtime.time.addTimeInterval(3)
            let result = try host.advance(expected: verify.id)
            let saved = try checkpoint(host)
            try #require(saved.id == result.id && saved.sequence?.highWater == 2)
            if !(0...3).contains(offset) {
                #expect(saved.transaction.step == .needsAttention)
                #expect(saved.completed.isEmpty && saved.sequence?.installed == 1)
                return
            }
            let change = try #require(saved.completed.first)
            #expect(saved.completed.count == 1 && change.previous == exchange.transaction.previous)
            #expect(change.lastCapture == last && change.next.start == capture)
            #expect(change.captureGap == TimeInterval(12 + offset))
            if recovery {
                #expect(saved.transaction.step == .rolledBack(change))
                #expect(change.next.build == change.previous.build)
                #expect(saved.sequence?.installed == 1)
            } else {
                #expect(saved.transaction.step == .updated(change))
                #expect(change.next.build == change.candidate && saved.sequence?.installed == 2)
            }
        }
    }

    @Test(arguments: [false, true])
    func confirmedPreSpawnFailureRestoresOnlyTheOriginal(failRecovery: Bool) throws {
        try withHost { host, runtime, id in
            let exchange = try host.advance(
                expected: id,
                lastCapture: runtime.time,
                stoppedLaunch: runtime.original
            )
            let launch = try host.advance(expected: exchange.id)
            runtime.beforeSpawnFailure = true
            let restore = try host.advance(expected: launch.id)
            try #require(restore.transaction.step == .restore)
            runtime.safety = .call
            #expect(throws: Failure.ineligible) { try host.advance(expected: restore.id) }
            try #require(runtime.launches == 1 && runtime.exchanges == 1)
            runtime.safety = .safe
            let relaunch = try host.advance(expected: restore.id)
            try #require(relaunch.transaction.step == .relaunch)
            runtime.beforeSpawnFailure = failRecovery
            let saved = try host.advance(expected: relaunch.id)
            if failRecovery {
                #expect(saved.transaction.step == .needsAttention && saved.completed.isEmpty)
                #expect(throws: Failure.conflict) { try host.advance(expected: saved.id) }
            } else {
                try #require(saved.transaction.step == .verifyRecovery)
                let done = try host.advance(expected: saved.id)
                let change = try #require(done.completed.first)
                #expect(done.transaction.step == .rolledBack(change))
                #expect(change.previous.build == change.next.build)
                #expect(done.sequence?.installed == 1 && done.sequence?.highWater == 2)
            }
            #expect(runtime.exchanges == 2 && runtime.launches == 2)
        }
    }

    @Test(arguments: [false, true])
    func interruptedLaunchRejectsAnIndependentReplacement(expired: Bool) throws {
        try withHost { host, runtime, id in
            let exchange = try host.advance(
                expected: id,
                lastCapture: runtime.time,
                stoppedLaunch: runtime.original
            )
            let launch = try host.advance(expected: exchange.id)
            runtime.interruptLaunch = true
            #expect(throws: Failure.unavailable) { try host.advance(expected: launch.id) }
            let attempt = try checkpoint(host)
            let build = attempt.transaction.candidate
            if expired { runtime.time.addTimeInterval(70) }
            runtime.process = .running(build: build, launchID: UUID())
            #expect(throws: Failure.conflict) { try host.advance(expected: attempt.id) }
            let retained = try checkpoint(host)
            #expect(retained.id == attempt.id && retained.completed.isEmpty)
            #expect(runtime.launches == 1 && runtime.exchanges == 1)
        }
    }

    @Test func failedLaunchWithNoRunningProcessRequiresAttention() throws {
        try withHost { host, runtime, id in
            let exchange = try host.advance(
                expected: id,
                lastCapture: runtime.time,
                stoppedLaunch: runtime.original
            )
            let launch = try host.advance(expected: exchange.id)
            runtime.failLaunch = true
            let blocked = try host.advance(expected: launch.id)
            #expect(blocked.transaction.step == .needsAttention)
            #expect(throws: Failure.conflict) { try host.advance(expected: blocked.id) }
            #expect(runtime.launches == 1 && blocked.completed.isEmpty)
            #expect(blocked.sequence?.installed == 1 && blocked.sequence?.highWater == 2)
        }
    }

    @Test func unsafeRuntimeOrChangedPairCannotExchange() throws {
        try withHost { host, runtime, id in
            let swap = try host.advance(
                expected: id,
                lastCapture: runtime.time,
                stoppedLaunch: runtime.original
            )
            runtime.safety = .call
            #expect(throws: Failure.ineligible) { try host.advance(expected: swap.id) }
            runtime.safety = .safe
            runtime.process = .unknown
            #expect(throws: Failure.ineligible) { try host.advance(expected: swap.id) }
            runtime.process = .stopped
            runtime.recoverable = false
            #expect(throws: Failure.ineligible) { try host.advance(expected: swap.id) }
            runtime.recoverable = true
            try StagedApp(root: host.candidate).write(Data([1]), "Resources/change")
            #expect(throws: UpdateIdentity.Failure.identityMismatch) {
                try host.advance(expected: swap.id)
            }
            #expect(runtime.exchanges == 0 && runtime.launches == 0)
        }
    }

    @Test(arguments: [false, true])
    func expiryBeforeExchangeOrLaunchRecoversOnlyTheOriginal(swapped: Bool) throws {
        try withHost { host, runtime, id in
            var saved = try host.advance(
                expected: id,
                lastCapture: runtime.time,
                stoppedLaunch: runtime.original
            )
            if swapped { saved = try host.advance(expected: saved.id) }
            runtime.time.addTimeInterval(60)
            saved = try host.advance(expected: saved.id)
            if swapped {
                try #require(saved.transaction.step == .restore)
                saved = try host.advance(expected: saved.id)
            }
            try #require(saved.transaction.step == .relaunch && runtime.launches == 0)
            #expect(runtime.exchanges == (swapped ? 2 : 0))
            saved = try host.advance(expected: saved.id)
            let done = try host.advance(expected: saved.id)
            let transition = try #require(done.completed.first)
            #expect(done.transaction.step == .rolledBack(transition))
            #expect(transition.previous.build == transition.next.build)
            #expect(done.sequence?.installed == 1 && done.sequence?.highWater == 2)
        }
    }
}
