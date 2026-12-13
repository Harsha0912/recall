import CryptoKit
import Foundation
import Testing

@testable import RecallKit

private typealias Gate = UpdateAssessment
private let epoch: Int64 = 1_800_000_000
private let now = Date(timeIntervalSince1970: Double(epoch))
private let day: TimeInterval = 86_400

private struct Pair {
    let old: URL
    let new: URL
    let key = Curve25519.Signing.PrivateKey()
    let identity = UpdateIdentity(check: signed)

    func review(
        source: UInt64 = 4,
        target: UInt64 = 6,
        issued: Int64 = epoch - 10,
        expires: Int64 = epoch + 60,
        channel: String = "stable"
    ) throws -> Gate.SignedReview {
        let payload = Gate.Review(
            channel: channel,
            installed: try identity.inspect(bundle: old),
            candidate: try identity.inspect(bundle: new),
            installedSequence: source,
            candidateSequence: target,
            issuedAt: issued,
            expiresAt: expires
        )
        return try Gate.SignedReview(
            payload: payload,
            signature: key.signature(for: payload.signingBytes())
        )
    }

    func assess(
        _ review: Gate.SignedReview?,
        trigger: UpdateCheck.Trigger = .manual,
        benchmark: UpdateCheck.Benchmark = .inactive,
        highWater: UInt64 = 5,
        observed: Date = now,
        time: Date = now,
        schema: Int? = 7,
        paused: Bool = false,
        safety: UpdateTransaction.Safety = .safe
    ) throws -> Gate.Report {
        let gate = Gate(channel: "stable", publicKey: key.publicKey, identity: identity)
        return try gate.assess(
            installed: old,
            candidate: new,
            review: review,
            history: .init(installedSequence: 4, highWater: highWater, lastObserved: observed),
            trigger: trigger,
            benchmark: benchmark,
            now: time,
            schema: schema,
            paused: paused,
            safety: safety
        )
    }
}

private func withPair(_ body: (Pair, StagedApp, StagedApp) throws -> Void) throws {
    try staged { old in
        try staged { app in
            var new = app
            new.info["RecallRevision"] = String(repeating: "b", count: 40)
            try new.save()
            try body(Pair(old: old.root, new: new.root), old, new)
        }
    }
}

@Suite
struct UpdateAssessmentTests {
    @Test func sameVersionUsesSignedOrderForBothTriggers() throws {
        try withPair { pair, _, _ in
            let signed = try pair.review()
            let encoded = try JSONEncoder().encode(signed)
            let decoded = try JSONDecoder().decode(Gate.SignedReview.self, from: encoded)
            let yesterday = now.addingTimeInterval(-day)
            let recent = now.addingTimeInterval(1 - day)
            for trigger in [UpdateCheck.Trigger.manual, .daily(lastCheck: yesterday)] {
                let result = try pair.assess(
                    decoded,
                    trigger: trigger,
                    benchmark: .active(since: yesterday)
                )
                #expect(result.decision == .eligible(sequence: 6))
                #expect(result.installed.version == result.candidate.version)
                #expect(result.installed.revision != result.candidate.revision)
                let early = try pair.assess(
                    decoded,
                    trigger: trigger,
                    benchmark: .active(since: recent)
                )
                #expect(early.decision == .baseline)
                #expect(early.nextCheck == now.addingTimeInterval(1))
            }
            let delayed = try pair.assess(signed, trigger: .daily(lastCheck: recent))
            #expect(delayed.decision == .notDue)
            #expect(delayed.nextCheck == now.addingTimeInterval(1))
            #expect(try pair.assess(signed).nextCheck == nil)
            #expect(
                try pair.assess(signed, trigger: .daily(lastCheck: nil)).nextCheck
                    == now.addingTimeInterval(day)
            )
            let current = Pair(old: pair.old, new: pair.old)
            #expect(try current.assess(nil).decision == .current)
        }
    }

    @Test func requiresTrustedExactReview() throws {
        try withPair { pair, old, new in
            let signed = try pair.review()
            let foreign = Pair(old: pair.old, new: pair.new)
            let altered = Gate.SignedReview(
                payload: try pair.review(target: 8).payload,
                signature: signed.signature
            )
            #expect(try pair.assess(nil).decision == .unreviewed)
            #expect(try foreign.assess(signed).decision == .unreviewed)
            #expect(try pair.assess(altered).decision == .unreviewed)
            #expect(try pair.assess(pair.review(channel: "preview")).decision == .unreviewed)
            try new.write(Data([1]), "Resources/change")
            #expect(try pair.assess(signed).decision == .unreviewed)
            let refreshed = try pair.review()
            try old.write(Data([2]), "Resources/change")
            #expect(try pair.assess(refreshed).decision == .unreviewed)
        }
    }

    @Test func rejectsReplayAndClockAnomalies() throws {
        try withPair { pair, _, _ in
            let signed = try pair.review()
            let future = now.addingTimeInterval(1)
            #expect(try pair.assess(signed, highWater: 6).decision == .replay)
            #expect(try pair.assess(signed, highWater: 7).decision == .replay)
            #expect(try pair.assess(pair.review(target: 4)).decision == .replay)
            #expect(try pair.assess(pair.review(source: 3)).decision == .uncertain)
            #expect(try pair.assess(signed, highWater: 3).decision == .uncertain)
            #expect(try pair.assess(pair.review(expires: epoch)).decision == .expired)
            #expect(try pair.assess(pair.review(issued: epoch + 1)).decision == .uncertain)
            #expect(
                try pair.assess(signed, time: .init(timeIntervalSince1970: .nan)).decision
                    == .uncertain
            )
            #expect(try pair.assess(signed, observed: future).decision == .uncertain)
            #expect(
                try pair.assess(signed, trigger: .daily(lastCheck: future)).decision == .uncertain
            )
            #expect(
                try pair.assess(signed, benchmark: .active(since: future)).decision == .uncertain
            )
            #expect(try pair.assess(signed, benchmark: .unknown).decision == .uncertain)
        }
    }

    @Test func signedReviewCannotOverrideLiveSafetyOrCompatibility() throws {
        try withPair { pair, old, app in
            let signed = try pair.review()
            #expect(try pair.assess(signed, paused: true).decision == .paused)
            #expect(try pair.assess(signed, safety: .call).decision == .call)
            #expect(try pair.assess(signed, safety: .unsafeCapture).decision == .unsafeCapture)
            #expect(try pair.assess(signed, safety: .uncertain).decision == .uncertain)
            #expect(try pair.assess(signed, schema: nil).decision == .incompatible)
            #expect(try pair.assess(signed, schema: 8).decision == .incompatible)
            var new = app
            new.info["RecallSchemaVersion"] = 8
            try new.save()
            #expect(try pair.assess(pair.review()).decision == .incompatible)
            try app.save()
            try old.binary("MacOS/recall-digest-worker")
            try old.framework("llama")
            #expect(try pair.assess(pair.review()).decision == .incompatible)
        }
    }
}

private typealias Journal = UpdateJournal
private typealias Transaction = UpdateTransaction

private struct SequenceTrial {
    let pair: Pair
    let review: Gate.SignedReview
    let directory: URL
    let key = SymmetricKey(size: .bits256)
    let original = UUID()

    init(_ pair: Pair) throws {
        self.pair = pair
        review = try pair.review()
        directory = pair.old.deletingLastPathComponent().appendingPathComponent("journal")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
    }

    var journal: Journal {
        let gate = Gate(channel: "stable", publicKey: pair.key.publicKey, identity: pair.identity)
        return Journal(directory: directory, key: key, assessment: gate)
    }

    var bootstrap: Journal.Origin {
        .bootstrap(
            history: .init(installedSequence: 4, highWater: 5, lastObserved: now),
            launchID: original
        )
    }

    var check: UpdateCheck {
        let old = review.payload.installed
        let new = review.payload.candidate
        return .init(
            installed: old,
            candidate: new,
            approval: .init(installed: old, candidate: new),
            benchmark: .inactive
        )
    }

    func observe(
        _ time: Date,
        swapped: Bool = false,
        launch: UUID? = nil,
        safety: Transaction.Safety = .safe,
        schema: Int = 7
    ) -> Transaction.Observation {
        let build = swapped ? check.candidate : check.installed
        return .init(
            time: time,
            safety: safety,
            verifiedInstalled: build,
            verifiedAlternate: swapped ? check.installed : check.candidate,
            schema: schema,
            runtime: launch.map { .running(build: build, launchID: $0) } ?? .stopped
        )
    }

    func reserve(
        _ origin: Journal.Origin,
        using authority: Journal? = nil,
        review: Gate.SignedReview? = nil,
        trigger: UpdateCheck.Trigger = .manual,
        benchmark: UpdateCheck.Benchmark = .inactive,
        paused: Bool = false,
        segment: Transaction.Segment? = nil,
        observation: Transaction.Observation? = nil
    ) throws -> Journal.Checkpoint {
        try (authority ?? journal).reserve(
            from: origin,
            installed: pair.old,
            candidate: pair.new,
            review: review ?? self.review,
            trigger: trigger,
            benchmark: benchmark,
            paused: paused,
            segment: segment ?? .init(build: check.installed, start: now),
            observation: observation ?? observe(now, launch: original)
        )
    }

    func finish(
        _ stop: Journal.Checkpoint,
        rollback: Bool,
        expireAt: Transaction.Step? = nil
    ) throws -> Journal.Checkpoint {
        let reserved = try #require(stop.sequence)
        var time =
            expireAt == nil
            ? stop.transaction.lastObservation.addingTimeInterval(1) : now.addingTimeInterval(59)
        func advance(
            _ step: Transaction.Step,
            swapped: Bool,
            launch: UUID? = nil,
            healthy: Bool? = nil
        ) throws {
            let saved = try #require(try journal.current())
            try #require(saved.transaction.step == step)
            #expect(saved.sequence == reserved)
            if step == expireAt { time = now.addingTimeInterval(60) }
            var health: Transaction.Health?
            if let healthy, let launch {
                health = .init(
                    launchID: launch,
                    firstCapture: time,
                    searchPassed: healthy,
                    mcpPassed: true
                )
            }
            _ = try journal.reconcile(
                expected: saved.id,
                check: check,
                observation: observe(time, swapped: swapped, launch: launch),
                paused: false,
                stoppedAtLastCapture: step == .stop ? stop.transaction.lastObservation : nil,
                health: health,
                rollbackSafe: rollback
            )
        }
        let candidate = UUID()
        try advance(.stop, swapped: false)
        if expireAt != .stop { try advance(.exchange, swapped: true) }
        if expireAt != .stop && expireAt != .exchange {
            try advance(.launch, swapped: true, launch: candidate)
            if expireAt != .launch {
                try advance(
                    .verify,
                    swapped: true,
                    launch: candidate,
                    healthy: !rollback || expireAt == .verify
                )
            }
            if rollback { try advance(.stopForRollback, swapped: true) }
        }
        if rollback {
            let recovery = UUID()
            if expireAt != .stop { try advance(.restore, swapped: false) }
            try advance(.relaunch, swapped: false, launch: recovery)
            try advance(.verifyRecovery, swapped: false, launch: recovery, healthy: true)
        }
        return try #require(try journal.current())
    }
}

@Suite
struct UpdateSequenceTests {
    @Test(arguments: [Transaction.Step.stop, .exchange, .launch, .verify])
    func expiryOnlyAllowsRecovery(_ step: UpdateTransaction.Step) throws {
        try withPair { pair, _, _ in
            let trial = try SequenceTrial(pair)
            let stop = try trial.reserve(trial.bootstrap)
            let recovered = try trial.finish(stop, rollback: true, expireAt: step)
            let change = try #require(recovered.completed.first)
            #expect(recovered.transaction.step == .rolledBack(change))
            #expect(change.next.build == trial.check.installed)
            #expect(recovered.sequence == stop.sequence)
        }
    }

    @Test func expiryWithoutSafeRestorationRequiresAttention() throws {
        try withPair { pair, _, _ in
            let trial = try SequenceTrial(pair)
            let stop = try trial.reserve(trial.bootstrap)
            let blocked = try trial.journal.reconcile(
                expected: stop.id,
                check: trial.check,
                observation: trial.observe(now.addingTimeInterval(61)),
                paused: false,
                stoppedAtLastCapture: now
            )
            #expect(blocked.transaction.step == .needsAttention)
            #expect(blocked.completed.isEmpty)
            #expect(try trial.journal.current()?.sequence == stop.sequence)
        }
    }

    @Test(arguments: [true, false])
    func manualAndDailyContendDuringBundleInspection(manualFirst: Bool) throws {
        try withPair { pair, _, _ in
            let trial = try SequenceTrial(pair)
            let daily = UpdateCheck.Trigger.daily(lastCheck: nil)
            let competing = manualFirst ? daily : .manual
            let other = try pair.review(target: 7)
            var attempted = false
            let identity = UpdateIdentity(check: { url in
                if !attempted {
                    attempted = true
                    #expect(throws: Journal.Failure.busy) {
                        try trial.reserve(trial.bootstrap, review: other, trigger: competing)
                    }
                }
                return signed(url)
            })
            let gate = Gate(channel: "stable", publicKey: pair.key.publicKey, identity: identity)
            let journal = Journal(directory: trial.directory, key: trial.key, assessment: gate)
            let winner = try trial.reserve(
                trial.bootstrap,
                using: journal,
                trigger: manualFirst ? .manual : daily
            )
            #expect(attempted)
            #expect(throws: Journal.Failure.conflict) {
                try trial.reserve(trial.bootstrap, review: other, trigger: competing)
            }
            let durable = try #require(try trial.journal.current())
            #expect(durable.id == winner.id)
            #expect(durable.transaction.step == .stop)
            #expect(durable.sequence?.highWater == 6)
            #expect(durable.completed.isEmpty)
        }
    }

    @Test func rollbackConsumesTheReviewAcrossRestart() throws {
        try withPair { pair, _, _ in
            let trial = try SequenceTrial(pair)
            let stop = try trial.reserve(trial.bootstrap, trigger: .daily(lastCheck: nil))
            #expect(
                stop.sequence
                    == Journal.SequenceState(
                        installed: 4,
                        highWater: 6,
                        issuedAt: epoch - 10,
                        expiresAt: epoch + 60
                    )
            )
            #expect(throws: Journal.Failure.conflict) {
                try trial.reserve(.continuing(expected: stop.id), review: pair.review(target: 7))
            }
            let recovered = try trial.finish(stop, rollback: true)
            let change = try #require(recovered.completed.first)
            #expect(recovered.transaction.step == .rolledBack(change))
            #expect(recovered.sequence == stop.sequence)
            let launch = try #require(recovered.transaction.activeLaunch)
            let observation = trial.observe(change.next.start, launch: launch)
            let origin = Journal.Origin.continuing(expected: recovered.id)
            let newer = try pair.review(target: 7)
            #expect(throws: Journal.Failure.ineligible) {
                try trial.reserve(origin, segment: change.next, observation: observation)
            }
            #expect(throws: Journal.Failure.conflict) {
                try trial.reserve(
                    trial.bootstrap,
                    review: newer,
                    segment: change.next,
                    observation: observation
                )
            }
            #expect(throws: Journal.Failure.ineligible) {
                try trial.journal.begin(
                    check: trial.check,
                    trigger: .manual,
                    segment: change.next,
                    observation: observation
                )
            }
            let next = try trial.reserve(
                origin,
                review: newer,
                segment: change.next,
                observation: observation
            )
            #expect(
                next.sequence
                    == Journal.SequenceState(
                        installed: 4,
                        highWater: 7,
                        issuedAt: epoch - 10,
                        expiresAt: epoch + 60
                    )
            )
            let updated = try trial.finish(next, rollback: false)
            let last = try #require(updated.completed.last)
            #expect(updated.transaction.step == .updated(last))
            #expect(updated.completed == [change, last])
            #expect(
                updated.sequence
                    == Journal.SequenceState(
                        installed: 7,
                        highWater: 7,
                        issuedAt: epoch - 10,
                        expiresAt: epoch + 60
                    )
            )
        }
    }

    @Test func rechecksTheSignedPairAndCurrentConditionsBeforeStopping() throws {
        try withPair { pair, _, new in
            let trial = try SequenceTrial(pair)
            let start = trial.bootstrap
            #expect(throws: Journal.Failure.conflict) {
                try trial.reserve(.continuing(expected: UUID()))
            }
            #expect(throws: Journal.Failure.conflict) {
                try trial.reserve(start, observation: trial.observe(now, launch: UUID()))
            }
            #expect(throws: Journal.Failure.ineligible) {
                try trial.reserve(start, review: pair.review(target: 5))
            }
            #expect(throws: Journal.Failure.ineligible) { try trial.reserve(start, paused: true) }
            #expect(throws: Journal.Failure.ineligible) {
                try trial.reserve(start, trigger: .daily(lastCheck: now))
            }
            #expect(throws: Journal.Failure.ineligible) {
                try trial.reserve(start, benchmark: .active(since: now))
            }
            for observation in [
                trial.observe(now, launch: trial.original, safety: .call),
                trial.observe(now, launch: trial.original, schema: 8),
                trial.observe(now.addingTimeInterval(-1), launch: trial.original),
                trial.observe(now.addingTimeInterval(60), launch: trial.original),
            ] {
                #expect(throws: Journal.Failure.ineligible) {
                    try trial.reserve(start, observation: observation)
                }
            }
            let altered = Gate.SignedReview(
                payload: try pair.review(target: 7).payload,
                signature: trial.review.signature
            )
            #expect(throws: Journal.Failure.ineligible) {
                try trial.reserve(start, review: altered)
            }
            try new.write(Data([1]), "Resources/changed")
            #expect(throws: Journal.Failure.ineligible) { try trial.reserve(start) }
            let resigned = try pair.review()
            #expect(throws: Journal.Failure.ineligible) {
                try trial.reserve(start, review: resigned)
            }
            #expect(try trial.journal.current() == nil)
        }
    }

    @Test func unsignedFixtureCannotSupplyReleaseHistory() throws {
        try withPair { pair, _, _ in
            let trial = try SequenceTrial(pair)
            let fixture = Journal(directory: trial.directory, key: trial.key)
            let pending = try fixture.begin(
                check: trial.check,
                trigger: .manual,
                segment: .init(build: trial.check.installed, start: now),
                observation: trial.observe(now, launch: trial.original)
            )
            #expect(throws: Journal.Failure.invalidRecord) {
                try trial.reserve(.continuing(expected: pending.id))
            }
            #expect(throws: Journal.Failure.invalidRecord) { try trial.reserve(trial.bootstrap) }
            #expect(try fixture.current()?.id == pending.id)
        }
    }

    @Test func sealedReservationRejectsOtherAuthoritiesAndCorruption() throws {
        try withPair { pair, _, _ in
            let trial = try SequenceTrial(pair)
            let stop = try trial.reserve(trial.bootstrap)
            for gate: Gate? in [
                nil, Gate(channel: "preview", publicKey: pair.key.publicKey),
                Gate(channel: "stable", publicKey: Curve25519.Signing.PrivateKey().publicKey),
            ] {
                let other = Journal(directory: trial.directory, key: trial.key, assessment: gate)
                #expect(throws: Journal.Failure.invalidRecord) { try other.current() }
            }
            for paused: Bool? in [nil, true] {
                #expect(throws: Journal.Failure.ineligible) {
                    try trial.journal.reconcile(
                        expected: stop.id,
                        check: trial.check,
                        observation: trial.observe(now),
                        paused: paused,
                        stoppedAtLastCapture: now
                    )
                }
            }
            let file = trial.directory.appendingPathComponent("updates.sealed")
            var bytes = try Data(contentsOf: file)
            bytes[0] ^= 1
            try bytes.write(to: file)
            #expect(throws: Journal.Failure.invalidRecord) { try trial.reserve(trial.bootstrap) }
            #expect(try Data(contentsOf: file) == bytes)
            try FileManager.default.removeItem(at: file)
            #expect(throws: Journal.Failure.conflict) {
                try trial.reserve(.continuing(expected: stop.id))
            }
        }
    }
}
