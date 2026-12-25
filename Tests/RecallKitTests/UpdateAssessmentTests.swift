import CryptoKit
import Darwin
import Foundation
import RecallCore
import RecallStorage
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

private final class CadenceFixture {
    let pair: Pair
    let review: Gate.SignedReview
    var time = now
    var timeDuringInspection: Date?
    var state: UpdateCadence.State? = .init(daily: .first, lastObserved: now)
    var benchmark = UpdateCheck.Benchmark.inactive
    var paused = false
    var safety = Transaction.Safety.safe
    var schema: Int? = 7
    var reads = 0
    var onRead: (() throws -> Void)?
    var rejectSave = false
    let lock = NSLock()

    struct Adapter: UpdateCadence.History {
        let store: CadenceFixture

        func withExclusiveAccess<T>(
            _ body: (UpdateCadence.State?, (UpdateCadence.State) throws -> Void) throws -> T
        ) throws -> T {
            guard store.lock.try() else { throw UpdateCadence.Failure.busy }
            defer { store.lock.unlock() }
            return try body(store.state) { next in
                if store.rejectSave { throw CocoaError(.fileWriteUnknown) }
                store.state = next
            }
        }
    }

    init(_ pair: Pair) throws {
        self.pair = pair
        review = try pair.review(expires: epoch + 86_401)
    }

    var coordinator: UpdateCadence {
        UpdateCadence(
            assessment: Gate(
                channel: "stable",
                publicKey: pair.key.publicKey,
                identity: UpdateIdentity(check: { url in
                    if let time = self.timeDuringInspection { self.time = time }
                    return signed(url)
                })
            ),
            history: Adapter(store: self),
            now: { self.time },
            evidence: {
                self.reads += 1
                try self.onRead?()
                return .init(
                    installed: self.pair.old,
                    candidate: self.pair.new,
                    review: self.review,
                    releases: .init(installedSequence: 4, highWater: 5, lastObserved: now),
                    benchmark: self.benchmark,
                    schema: self.schema,
                    paused: self.paused,
                    safety: self.safety
                )
            }
        )
    }
}

@Suite
struct UpdateCadenceTests {
    @Test func authorizationExpiresDuringBundleInspection() throws {
        try withPair { pair, _, _ in
            for trigger in [UpdateCadence.Trigger.manual, .daily] {
                let fixture = try CadenceFixture(pair)
                let expiry = Date(timeIntervalSince1970: Double(fixture.review.payload.expiresAt))
                fixture.time = expiry.addingTimeInterval(-1)
                fixture.timeDuringInspection = expiry
                let result = try fixture.coordinator.check(trigger)
                #expect(result.report?.decision == .expired)
                #expect(fixture.state?.lastObserved == expiry)
            }
        }
    }

    @Test func regressedCompletionClockCannotLowerTheRestartBoundary() throws {
        try withPair { pair, _, _ in
            for trigger in [UpdateCadence.Trigger.manual, .daily] {
                let fixture = try CadenceFixture(pair)
                let high = now.addingTimeInterval(600)
                fixture.onRead = { [unowned fixture] in fixture.time = high }
                fixture.timeDuringInspection = now.addingTimeInterval(300)
                #expect(throws: UpdateCadence.Failure.discontinuity) {
                    try fixture.coordinator.check(trigger)
                }
                #expect(fixture.state?.lastObserved == high)
                let restarted = try CadenceFixture(pair)
                restarted.state = fixture.state
                restarted.time = now.addingTimeInterval(301)
                #expect(throws: UpdateCadence.Failure.discontinuity) {
                    try restarted.coordinator.check(.manual)
                }
                #expect(restarted.reads == 0)
            }
        }
    }

    @Test func manualAndRestartPreserveTheExactDailyBoundary() throws {
        try withPair { pair, _, _ in
            let fixture = try CadenceFixture(pair)
            fixture.benchmark = .active(since: now.addingTimeInterval(1 - day))
            let first = now.addingTimeInterval(1)
            for trigger in [UpdateCadence.Trigger.manual, .daily] {
                let early = try fixture.coordinator.check(trigger)
                #expect(early.report?.decision == .baseline)
                #expect(early.nextDaily == first)
            }
            fixture.time = first
            let checked = try fixture.coordinator.check(.daily)
            let report = try #require(checked.report)
            #expect(report.installed == fixture.review.payload.installed)
            #expect(report.candidate == fixture.review.payload.candidate)
            #expect(report.decision == .eligible(sequence: 6))
            let due = first.addingTimeInterval(day)
            #expect(checked.nextDaily == due)

            let restarted = try CadenceFixture(pair)
            restarted.state = try JSONDecoder().decode(
                UpdateCadence.State.self,
                from: JSONEncoder().encode(fixture.state)
            )
            restarted.time = due.addingTimeInterval(-1)
            let manual = try restarted.coordinator.check(.manual)
            #expect(manual.report?.decision == .eligible(sequence: 6))
            #expect(manual.nextDaily == due)
            let waiting = try restarted.coordinator.check(.daily)
            #expect(waiting.report == nil)
            #expect(waiting.nextDaily == due)
            #expect(restarted.reads == 1)
            restarted.time = due
            let next = try restarted.coordinator.check(.daily)
            #expect(next.report?.decision == .expired)
            #expect(next.nextDaily == due.addingTimeInterval(day))
            #expect(try restarted.coordinator.check(.manual).report?.decision == .expired)
        }
    }

    @Test func manualUsesFreshSafetyWithoutConsumingADailyCheck() throws {
        try withPair { pair, _, _ in
            let fixture = try CadenceFixture(pair)
            let shared = fixture.coordinator
            fixture.paused = true
            #expect(try shared.check(.manual).report?.decision == .paused)
            fixture.paused = false
            fixture.safety = .call
            #expect(try shared.check(.manual).report?.decision == .call)
            fixture.safety = .unsafeCapture
            #expect(try shared.check(.manual).report?.decision == .unsafeCapture)
            fixture.safety = .safe
            fixture.schema = nil
            #expect(try shared.check(.manual).report?.decision == .incompatible)
            #expect(fixture.state?.daily == .first)
        }
    }

    @Test func temporarySafetyHoldsRetryAfterRestartWithoutConsumingTheDay() throws {
        try withPair { pair, _, _ in
            for hold in [Gate.Decision.call, .paused, .unsafeCapture] {
                let fixture = try CadenceFixture(pair)
                let previous = UpdateCadence.State.Daily.checked(now.addingTimeInterval(-day))
                fixture.state?.daily = previous
                fixture.paused = hold == .paused
                if hold == .call { fixture.safety = .call }
                if hold == .unsafeCapture { fixture.safety = .unsafeCapture }
                let deferred = try fixture.coordinator.check(.daily)
                #expect(deferred.report?.decision == hold)
                #expect(deferred.report?.nextCheck == deferred.nextDaily)
                #expect(deferred.nextDaily == now.addingTimeInterval(300))
                #expect(fixture.state?.daily == previous)

                let restarted = try CadenceFixture(pair)
                restarted.state = try JSONDecoder().decode(
                    UpdateCadence.State.self,
                    from: JSONEncoder().encode(fixture.state)
                )
                restarted.time = now.addingTimeInterval(299)
                #expect(try restarted.coordinator.check(.daily).report == nil)
                restarted.time = deferred.nextDaily
                let result = try restarted.coordinator.check(.daily)
                #expect(result.report?.decision == .eligible(sequence: 6))
                #expect(result.nextDaily == restarted.time.addingTimeInterval(day))
            }
        }
    }

    @Test func skippedChecksRememberTimeAndManualChecksCanCrossTheDeadline() throws {
        try withPair { pair, _, _ in
            let fixture = try CadenceFixture(pair)
            let due = try fixture.coordinator.check(.daily).nextDaily
            fixture.time = due.addingTimeInterval(-2)
            #expect(try fixture.coordinator.check(.daily).report == nil)
            fixture.time = due.addingTimeInterval(-3)
            #expect(throws: UpdateCadence.Failure.discontinuity) {
                try fixture.coordinator.check(.manual)
            }
            fixture.time = due.addingTimeInterval(-1)
            let second = fixture.coordinator
            fixture.onRead = { [unowned fixture] in
                fixture.onRead = nil
                fixture.time = due.addingTimeInterval(1)
                #expect(throws: UpdateCadence.Failure.busy) { try second.check(.daily) }
            }
            let manual = try fixture.coordinator.check(.manual)
            #expect(manual.nextDaily == fixture.time)
            #expect(fixture.state?.daily == .checked(now))
            #expect(fixture.reads == 2)
            let completed = try second.check(.daily)
            #expect(completed.nextDaily == fixture.time.addingTimeInterval(day))
        }
    }

    @Test func overlappingChecksAndFailedAttemptsCannotSpin() throws {
        try withPair { pair, _, _ in
            let fixture = try CadenceFixture(pair)
            fixture.onRead = {
                fixture.onRead = nil
                #expect(throws: UpdateCadence.Failure.busy) {
                    try fixture.coordinator.check(.manual)
                }
                fixture.time = now.addingTimeInterval(360)
                throw CocoaError(.fileReadUnknown)
            }
            #expect(throws: CocoaError.self) { try fixture.coordinator.check(.daily) }
            let waiting = try fixture.coordinator.check(.daily)
            #expect(waiting.report == nil)
            #expect(waiting.nextDaily == fixture.time.addingTimeInterval(300))
            #expect(fixture.reads == 1)
            fixture.time = waiting.nextDaily
            fixture.benchmark = .unknown
            let uncertain = try fixture.coordinator.check(.daily)
            #expect(uncertain.report?.decision == .uncertain)
            #expect(uncertain.nextDaily > fixture.time)
            #expect(try fixture.coordinator.check(.daily).report == nil)
            #expect(fixture.state?.daily == .first)
            #expect(fixture.reads == 2)
        }
    }

    @Test func aFailedCompletionWriteWithholdsEligibilityAndKeepsTheRetryDelay() throws {
        try withPair { pair, _, _ in
            let fixture = try CadenceFixture(pair)
            fixture.onRead = { [unowned fixture] in fixture.rejectSave = true }
            #expect(throws: CocoaError.self) { try fixture.coordinator.check(.daily) }
            #expect(fixture.state?.daily == .first)
            let waiting = try fixture.coordinator.check(.daily)
            #expect(waiting.report == nil)
            #expect(waiting.nextDaily == now.addingTimeInterval(300))
            #expect(fixture.reads == 1)
        }
    }

    @Test func missingHistoryAndInvalidTimeFailBeforeInspection() throws {
        try withPair { pair, _, _ in
            let fixture = try CadenceFixture(pair)
            for state: UpdateCadence.State? in [
                nil,
                .init(daily: .first, lastObserved: now, delay: .retry(now.addingTimeInterval(301))),
                .init(daily: .first, lastObserved: now.addingTimeInterval(1)),
                .init(daily: .checked(now), lastObserved: now.addingTimeInterval(-1)),
                .init(
                    daily: .first,
                    lastObserved: now,
                    delay: .retry(.init(timeIntervalSince1970: .nan))
                ),
            ] {
                fixture.state = state
                for trigger in [UpdateCadence.Trigger.manual, .daily] {
                    #expect(throws: UpdateCadence.Failure.discontinuity) {
                        try fixture.coordinator.check(trigger)
                    }
                }
            }
            #expect(fixture.reads == 0)
        }
    }
}

private struct DiskCadence {
    let fixture: CadenceFixture
    let directory: URL
    let key = SymmetricKey(size: .bits256)

    init(_ pair: Pair) throws {
        fixture = try CadenceFixture(pair)
        directory = pair.old.deletingLastPathComponent().appendingPathComponent("cadence")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
    }

    var file: URL { directory.appendingPathComponent("cadence.sealed") }

    var history: UpdateCadenceHistory {
        .init(directory: directory, key: key, assessment: fixture.coordinator.assessment)
    }

    var coordinator: UpdateCadence {
        let base = fixture.coordinator
        return .init(
            assessment: base.assessment,
            history: history,
            now: base.now,
            evidence: base.evidence
        )
    }
}

@Suite
struct UpdateCadenceHistoryTests {
    @Test func dailyCompletionAndManualClockSurviveReopen() throws {
        try withPair { pair, _, _ in
            let disk = try DiskCadence(pair)
            #expect(throws: UpdateCadence.Failure.discontinuity) {
                try disk.coordinator.check(.daily)
            }
            try disk.history.bootstrap(at: now)
            #expect(throws: Journal.Failure.conflict) { try disk.history.bootstrap(at: now) }
            let first = try disk.coordinator.check(.daily)
            #expect(first.report?.decision == .eligible(sequence: 6))
            disk.fixture.time = now.addingTimeInterval(10)
            #expect(try disk.coordinator.check(.manual).nextDaily == first.nextDaily)
            disk.fixture.time = now.addingTimeInterval(9)
            #expect(throws: UpdateCadence.Failure.discontinuity) {
                try disk.coordinator.check(.manual)
            }
            disk.fixture.time = first.nextDaily.addingTimeInterval(-1)
            #expect(try disk.coordinator.check(.daily).report == nil)
            disk.fixture.time = first.nextDaily
            #expect(try disk.coordinator.check(.daily).report?.decision == .eligible(sequence: 6))
            try FileManager.default.removeItem(at: disk.file)
            #expect(throws: UpdateCadence.Failure.discontinuity) {
                try disk.coordinator.check(.manual)
            }
        }
    }

    @Test func interruptionKeepsTheLastSyncedReservationAndReleasesTheLock() throws {
        try withPair { pair, _, _ in
            let disk = try DiskCadence(pair)
            try disk.history.bootstrap(at: now)
            let retry = now.addingTimeInterval(300)
            #expect(throws: CocoaError.self) {
                try disk.history.withExclusiveAccess { state, save in
                    var pending = try #require(state)
                    pending.delay = .retry(retry)
                    try save(pending)
                    #expect(throws: UpdateCadence.Failure.busy) {
                        try disk.coordinator.check(.manual)
                    }
                    throw CocoaError(.fileReadUnknown)
                }
            }
            let waiting = try disk.coordinator.check(.daily)
            #expect(waiting.report == nil)
            #expect(waiting.nextDaily == retry)
            disk.fixture.time = retry
            #expect(try disk.coordinator.check(.daily).report?.decision == .eligible(sequence: 6))
        }
    }

    @Test func staleOrUnauthenticatedHistoryCannotBeOverwritten() throws {
        try withPair { pair, _, _ in
            let disk = try DiskCadence(pair)
            try disk.history.bootstrap(at: now)
            let initial = try Data(contentsOf: disk.file)
            _ = try disk.coordinator.check(.daily)
            let sealed = try Data(contentsOf: disk.file)
            #expect(throws: Journal.Failure.conflict) {
                try disk.history.withExclusiveAccess { state, save in
                    let output = try FileHandle(forWritingTo: disk.file)
                    defer { try? output.close() }
                    try output.truncate(atOffset: 0)
                    try output.write(contentsOf: initial)
                    try save(try #require(state))
                }
            }
            #expect(try Data(contentsOf: disk.file) == initial)
            let foreign = UpdateCadenceHistory(
                directory: disk.directory,
                key: disk.key,
                assessment: Gate(channel: "preview", publicKey: pair.key.publicKey)
            )
            #expect(throws: Journal.Failure.invalidRecord) { try foreign.bootstrap(at: now) }
            let wrongKey = UpdateCadenceHistory(
                directory: disk.directory,
                key: .init(size: .bits256),
                assessment: disk.fixture.coordinator.assessment
            )
            #expect(throws: Journal.Failure.invalidRecord) { try wrongKey.bootstrap(at: now) }
            let journal = Journal(directory: disk.directory, key: disk.key)
            try #require(
                FileManager.default.createFile(
                    atPath: disk.directory.appendingPathComponent("updates.sealed").path,
                    contents: sealed,
                    attributes: [.posixPermissions: 0o600]
                )
            )
            #expect(throws: Journal.Failure.invalidRecord) { try journal.current() }
            var damaged = sealed
            damaged[0] ^= 1
            for bytes in [damaged, Data(), Data(count: 4097)] {
                try bytes.write(to: disk.file)
                #expect(throws: Journal.Failure.invalidRecord) {
                    try disk.coordinator.check(.daily)
                }
                #expect(throws: Journal.Failure.invalidRecord) {
                    try disk.history.bootstrap(at: now)
                }
                #expect(try Data(contentsOf: disk.file) == bytes)
            }
        }
    }

    @Test func redirectedHistoryAndLockAreRejected() throws {
        try withPair { pair, _, _ in
            let disk = try DiskCadence(pair)
            try disk.history.bootstrap(at: now)
            let files = FileManager.default
            for name in ["cadence.sealed", "cadence.lock"] {
                let path = disk.directory.appendingPathComponent(name)
                let outside = disk.directory.deletingLastPathComponent().appendingPathComponent(
                    name
                )
                try files.moveItem(at: path, to: outside)
                let original = try Data(contentsOf: outside)
                try files.createSymbolicLink(at: path, withDestinationURL: outside)
                #expect(throws: Journal.Failure.unavailable) { try disk.coordinator.check(.daily) }
                #expect(try Data(contentsOf: outside) == original)
                try files.removeItem(at: path)
                try files.linkItem(at: outside, to: path)
                #expect(throws: Journal.Failure.self) { try disk.coordinator.check(.daily) }
                #expect(try Data(contentsOf: outside) == original)
                try files.removeItem(at: path)
                try files.moveItem(at: outside, to: path)
            }
        }
    }
}

private final class Preparation {
    let trial: SequenceTrial
    let gate: Gate
    var time = now
    var benchmark = UpdateCheck.Benchmark.active(since: now.addingTimeInterval(-day))
    var paused = false
    var safety = Transaction.Safety.safe
    var schema: Int? = 7
    var launch: UUID
    var runtime: Transaction.Runtime?
    var observations = 0
    var onObservation: ((Int) throws -> Void)?

    init(_ pair: Pair) throws {
        trial = try SequenceTrial(pair)
        launch = trial.original
        gate = Gate(channel: "stable", publicKey: pair.key.publicKey, identity: pair.identity)
        try history.bootstrap(at: now)
    }

    var history: UpdateCadenceHistory {
        .init(directory: trial.directory, key: trial.key, assessment: gate)
    }

    var coordinator: UpdateCoordinator {
        UpdateCoordinator(
            directory: trial.directory,
            key: trial.key,
            assessment: gate,
            now: { self.time },
            observe: {
                self.observations += 1
                try self.onObservation?(self.observations)
                return .init(
                    benchmark: self.benchmark,
                    paused: self.paused,
                    safety: self.safety,
                    schema: self.schema,
                    runtime: self.runtime
                        ?? .running(build: self.trial.check.installed, launchID: self.launch)
                )
            }
        )
    }

    func verifyStop(_ id: UUID) throws -> UpdateCoordinator.ConfirmedStop {
        try coordinator.verifyBeforeStop(
            expected: id,
            installed: trial.pair.old,
            candidate: trial.pair.new
        )
    }

    func prepare(
        _ trigger: UpdateCadence.Trigger,
        from origin: Journal.Origin? = nil,
        segment: Transaction.Segment? = nil,
        review: Gate.SignedReview? = nil
    ) throws -> UpdateCoordinator.Result {
        return try coordinator.prepare(
            trigger,
            from: origin ?? trial.bootstrap,
            installed: trial.pair.old,
            candidate: trial.pair.new,
            review: review ?? trial.review,
            segment: segment
                ?? .init(build: trial.check.installed, start: now.addingTimeInterval(-day))
        )
    }
}

private struct LocalStage {
    let run: Preparation
    let bridge: UpdateActivation
    let candidate: URL
    let file: URL

    init(_ pair: Pair, pendingIn dataDirectory: URL? = nil) throws {
        run = try Preparation(pair)
        let trial = run.trial
        let directory: URL
        if let dataDirectory {
            directory = dataDirectory.appendingPathComponent("pending-update", isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            directory = trial.directory
        }
        bridge = UpdateActivation(
            directory: trial.directory,
            key: SymmetricKey(size: .bits256),
            installed: trial.check.installed.revision
        )
        candidate = directory.appendingPathComponent("Alternate.app")
        file = directory.appendingPathComponent("review.json")
        try FileManager.default.copyItem(at: pair.new, to: candidate)
        try write(trial.review.encodedForStaging())
    }

    func write(_ data: Data) throws {
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func publish(from origin: Journal.Origin? = nil, segment: Transaction.Segment? = nil) throws
        -> UpdateDelivery
    {
        let trial = run.trial
        let coordinator = run.coordinator
        let stage = try UpdateStage(
            in: file.deletingLastPathComponent(),
            assessment: coordinator.assessment
        )
        return try UpdateDelivery(
            activation: bridge,
            coordinator: coordinator,
            from: origin ?? trial.bootstrap,
            installed: trial.pair.old,
            candidate: stage.candidate,
            review: stage.review,
            segment: segment ?? .init(build: trial.check.installed, start: now),
            validateStage: stage.validate,
            idle: { true }
        )
    }
}

@Suite
struct UpdateStageTests {
    @Test(arguments: [UpdateActivation.Trigger.manual, .daily])
    func signedStagePreservesVersionAndSequence(_ trigger: UpdateActivation.Trigger) throws {
        try withPair { pair, _, _ in
            let stage = try LocalStage(pair)
            let trial = stage.run.trial
            let delivery = try stage.publish()
            let offer = try #require(try stage.bridge.current(at: now))
            #expect(offer.candidate == trial.check.candidate.revision)
            _ = try stage.bridge.request(trigger, expected: offer.id, at: now)
            guard case .reserved(let id, let outcome) = try delivery.prepareRequested()
            else { Issue.record("Missing reservation"); return }
            #expect(outcome.report?.installed == trial.check.installed)
            #expect(outcome.report?.candidate == trial.check.candidate)
            #expect(outcome.report?.decision == .eligible(sequence: 6))
            #expect(try trial.journal.current()?.id == id)
        }
    }

    @Test(arguments: [
        "missing", "link", "multipleLinks", "public", "oversize", "extraField", "unsigned",
        "wrongKey", "channel", "stale", "redirect", "modified", "launch", "expiry", "removed",
    ])
    func rejectedStageCannotPublish(_ change: String) throws {
        try withPair { pair, _, _ in
            let stage = try LocalStage(pair)
            let run = stage.run
            let trial = run.trial
            let fm = FileManager.default
            let other = trial.directory.appendingPathComponent("other")
            switch change {
            case "missing": try fm.removeItem(at: stage.file)
            case "link":
                try fm.moveItem(at: stage.file, to: other)
                try fm.createSymbolicLink(at: stage.file, withDestinationURL: other)
            case "multipleLinks": try fm.linkItem(at: stage.file, to: other)
            case "public":
                try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: stage.file.path)
            case "oversize": try stage.write(Data(repeating: 0, count: 16 * 1024 + 1))
            case "extraField":
                let bytes = try trial.review.encodedForStaging()
                try stage.write(Data(#"{"path":"elsewhere","#.utf8) + bytes.dropFirst())
            case "unsigned":
                let unsigned = Gate.SignedReview(payload: trial.review.payload, signature: Data())
                try stage.write(unsigned.encodedForStaging())
            case "wrongKey":
                let foreign = Pair(old: pair.old, new: pair.new)
                try stage.write(foreign.review().encodedForStaging())
            case "channel": try stage.write(pair.review(channel: "other").encodedForStaging())
            case "stale": try stage.write(pair.review(target: 5).encodedForStaging())
            case "redirect":
                try fm.removeItem(at: stage.candidate)
                try fm.createSymbolicLink(at: stage.candidate, withDestinationURL: pair.new)
            case "modified":
                try StagedApp(root: stage.candidate).write(Data([1]), "Resources/added")
            case "launch": run.launch = UUID()
            case "expiry": run.onObservation = { if $0 == 2 { run.time.addTimeInterval(60) } }
            case "removed":
                run.onObservation = { if $0 == 2 { try fm.removeItem(at: stage.file) } }
            default: Issue.record("Unknown change")
            }
            defer { run.onObservation = nil }
            switch change {
            case "missing", "link", "removed":
                #expect(throws: Journal.Failure.unavailable) { try stage.publish() }
            case "multipleLinks", "public", "oversize", "extraField":
                #expect(throws: Journal.Failure.invalidRecord) { try stage.publish() }
            case "unsigned", "wrongKey", "channel":
                #expect(throws: Journal.Failure.ineligible) { try stage.publish() }
                #expect(run.observations == 0)
            case "launch":
                #expect(throws: Journal.Failure.conflict) { try stage.publish() }
            case "redirect":
                #expect(throws: UpdateIdentity.Failure.invalidBundle) { try stage.publish() }
            default:
                #expect(throws: Journal.Failure.ineligible) { try stage.publish() }
            }
            #expect(try stage.bridge.current(at: now) == nil)
            #expect(try trial.journal.current() == nil)
        }
    }

    @Test func aConcurrentReservationPreventsPublication() throws {
        try withPair { pair, _, _ in
            let stage = try LocalStage(pair)
            let trial = stage.run.trial
            var winner: UUID?
            stage.run.onObservation = { index in
                if index == 2 { winner = try trial.reserve(trial.bootstrap).id }
            }
            #expect(throws: Journal.Failure.conflict) { try stage.publish() }
            #expect(try stage.bridge.current(at: now) == nil)
            let saved = try #require(try trial.journal.current())
            #expect(saved.id == winner)
        }
    }

    @Test func replacingTheReviewInvalidatesTheRequestedOffer() throws {
        try withPair { pair, _, _ in
            let stage = try LocalStage(pair)
            let delivery = try stage.publish()
            _ = try stage.bridge.request(.manual, expected: delivery.offer.id, at: now)
            try stage.write(pair.review(target: 7).encodedForStaging())
            #expect(throws: Journal.Failure.conflict) { try delivery.prepareRequested() }
            #expect(try stage.run.trial.journal.current() == nil)
        }
    }

    @Test func onlyTheRecoveredSegmentAndLaunchCanContinue() throws {
        try withPair { pair, _, _ in
            let stage = try LocalStage(pair)
            let trial = stage.run.trial
            let saved = try trial.finish(trial.reserve(trial.bootstrap), rollback: true)
            let next = try #require(saved.completed.last?.next)
            let origin = Journal.Origin.continuing(expected: saved.id)
            stage.run.time = saved.transaction.lastObservation
            try stage.write(pair.review(target: 7).encodedForStaging())
            #expect(throws: Journal.Failure.conflict) {
                try stage.publish(from: origin, segment: next)
            }
            stage.run.launch = try #require(saved.transaction.activeLaunch)
            #expect(throws: Journal.Failure.conflict) { try stage.publish(from: origin) }
            #expect(try stage.bridge.current(at: stage.run.time) == nil)
            let fresh = try stage.publish(from: origin, segment: next)
            #expect(fresh.offer.candidate == trial.check.candidate.revision)
            #expect(try trial.journal.current()?.id == saved.id)
        }
    }
}

@Suite
struct StagedUpdateLifecycleTests {
    @Test(arguments: [false, true])
    func preverifiedStageAppliesOrRestoresAfterFailedHealth(mcpFails: Bool) throws {
        try withPair { pair, old, new in
            func enroll(_ fixture: StagedApp, sequence: String) throws -> StagedApp {
                var app = fixture
                app.info["CFBundleShortVersionString"] = RecallVersion.current
                app.info["CFBundleVersion"] = RecallVersion.current
                app.info["RecallSchemaVersion"] = Schema.latestVersion
                app.info["RecallUpdateChannel"] = "stable"
                app.info["RecallUpdateReviewKey"] = pair.key.publicKey.rawRepresentation
                    .base64EncodedString()
                app.info["RecallUpdateSequence"] = sequence
                try app.save()
                return app
            }

            let installed = try enroll(old, sequence: "4")
            _ = try enroll(new, sequence: "6")
            let dataDirectory = pair.old.deletingLastPathComponent()
            let stage = try LocalStage(pair, pendingIn: dataDirectory)
            let run = stage.run
            let trial = run.trial
            run.schema = trial.check.installed.schema
            let preview = try #require(
                StagedUpdatePreview(
                    info: installed.info,
                    bundle: pair.old,
                    dataDirectory: dataDirectory
                )
            )
            let candidate = trial.check.candidate
            let expires = Date(timeIntervalSince1970: Double(trial.review.payload.expiresAt))
            #expect(
                preview.inspect(identity: pair.identity, now: { run.time })
                    == .verified(revision: candidate.revision, checkedAt: now, expiresAt: expires)
            )
            #expect(try trial.journal.current() == nil)

            let previous = Transaction.Segment(
                build: trial.check.installed,
                start: now.addingTimeInterval(-day)
            )
            for unsafe in [Transaction.Safety.call, .unsafeCapture, .uncertain] {
                run.safety = unsafe
                #expect(throws: Journal.Failure.ineligible) { try stage.publish(segment: previous) }
            }
            run.safety = .safe
            run.paused = true
            #expect(throws: Journal.Failure.ineligible) { try stage.publish(segment: previous) }
            run.paused = false
            #expect(try stage.bridge.current(at: run.time) == nil)
            #expect(try trial.journal.current() == nil)
            let delivery = try stage.publish(segment: previous)
            #expect(delivery.offer.candidate == candidate.revision)
            _ = try stage.bridge.request(.manual, expected: delivery.offer.id, at: now)
            guard case .reserved(let reservation, _) = try delivery.prepareRequested() else {
                Issue.record("Expected a reservation for the verified stage")
                return
            }
            let coordinator = run.coordinator
            let stop = try coordinator.verifyBeforeStop(
                expected: reservation,
                installed: pair.old,
                candidate: stage.candidate
            )
            #expect(stop.check.candidate == candidate)

            let lastCapture = run.time
            run.runtime = .stopped
            var launches: [UpdateBuild] = []
            var stoppedForRollback: [UUID] = []
            var firstCapture: Date?
            let host = UpdateHost(
                coordinator: coordinator,
                installed: pair.old,
                candidate: stage.candidate,
                exchange: {
                    try #require(
                        renamex_np(pair.old.path, stage.candidate.path, UInt32(RENAME_SWAP)) == 0
                    )
                },
                launch: { build, id in
                    try #require(try pair.identity.inspect(bundle: pair.old) == build)
                    launches.append(build)
                    firstCapture = run.time.addingTimeInterval(1)
                    run.runtime = .running(build: build, launchID: id)
                },
                stopForRollback: { id in
                    try #require(run.runtime == .running(build: candidate, launchID: id))
                    stoppedForRollback.append(id)
                    run.runtime = .stopped
                },
                health: { id in
                    let build = try #require(launches.last)
                    try #require(run.runtime == .running(build: build, launchID: id))
                    return .init(
                        launchID: id,
                        firstCapture: firstCapture,
                        searchPassed: true,
                        mcpPassed: build != candidate || !mcpFails
                    )
                },
                rollbackSafe: { $0 == previous.build }
            )

            func advance(_ checkpoint: Journal.Checkpoint, to step: Transaction.Step) throws
                -> Journal.Checkpoint
            {
                run.time.addTimeInterval(2)
                let result = try host.advance(expected: checkpoint.id)
                try #require(result.transaction.step == step)
                return result
            }

            let exchange = try host.advance(
                expected: stop.id,
                lastCapture: lastCapture,
                stoppedLaunch: trial.original
            )
            try #require(exchange.transaction.step == .exchange)
            let launch = try advance(exchange, to: .launch)
            let verify = try advance(launch, to: .verify)
            var finalVerification = verify
            if mcpFails {
                let rollback = try advance(verify, to: .stopForRollback)
                #expect(rollback.completed.isEmpty)
                let restore = try advance(rollback, to: .restore)
                let relaunch = try advance(restore, to: .relaunch)
                finalVerification = try advance(relaunch, to: .verifyRecovery)
                let failedLaunch = try #require(verify.transaction.activeLaunch)
                #expect(stoppedForRollback == [failedLaunch])
                #expect(launches == [candidate, previous.build])
            } else {
                #expect(stoppedForRollback.isEmpty)
                #expect(launches == [candidate])
            }

            run.time.addTimeInterval(2)
            let finished = try host.advance(expected: finalVerification.id)
            let saved = try #require(try trial.journal.current())
            let retained = try #require(saved.completed.first)
            let expectedBuild = mcpFails ? previous.build : candidate
            let alternateBuild = mcpFails ? candidate : previous.build
            let resumedAt = try #require(firstCapture)
            #expect(saved.id == finished.id && saved.completed.count == 1)
            let expectedStep =
                mcpFails ? Transaction.Step.rolledBack(retained) : .updated(retained)
            #expect(saved.transaction.step == expectedStep)
            #expect(retained.previous == previous && retained.lastCapture == lastCapture)
            #expect(retained.containsPreviousInterval(from: previous.start, to: lastCapture))
            #expect(retained.candidate == candidate)
            #expect(retained.next == .init(build: expectedBuild, start: resumedAt))
            #expect(retained.captureGap == (mcpFails ? 13 : 5))
            #expect(saved.sequence?.installed == (mcpFails ? 4 : 6))
            #expect(saved.sequence?.highWater == 6)
            #expect(try pair.identity.inspect(bundle: pair.old) == expectedBuild)
            #expect(try pair.identity.inspect(bundle: stage.candidate) == alternateBuild)
            if mcpFails {
                #expect(throws: Journal.Failure.ineligible) {
                    try stage.publish(from: .continuing(expected: saved.id), segment: retained.next)
                }
                #expect(try stage.bridge.current(at: run.time) == nil)
                #expect(try trial.journal.current()?.id == saved.id)
            } else {
                #expect(
                    preview.inspect(identity: pair.identity, now: { run.time })
                        == .onDisk(revision: candidate.revision)
                )
            }
        }
    }
}

@Suite
struct UpdateCoordinatorTests {
    @Test(arguments: [UpdateActivation.Trigger.manual, .daily])
    func menuAndDailyRequestsUseTheSameStopGate(_ trigger: UpdateActivation.Trigger) throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            let trial = run.trial
            let bridge = UpdateActivation(
                directory: trial.directory,
                key: SymmetricKey(size: .bits256),
                installed: trial.check.installed.revision
            )
            let delivery = try UpdateDelivery(
                activation: bridge,
                coordinator: run.coordinator,
                from: trial.bootstrap,
                installed: pair.old,
                candidate: pair.new,
                review: trial.review,
                segment: .init(build: trial.check.installed, start: now.addingTimeInterval(-day)),
                idle: { trigger == .daily }
            )
            if let _ = try delivery.prepareRequested() { Issue.record("Unexpected request") }
            let offer = try #require(try bridge.current(at: now))
            _ = try bridge.request(trigger, expected: offer.id, at: now)
            guard case .reserved(let id, _) = try delivery.prepareRequested()
            else { Issue.record("No reservation"); return }
            if let _ = try delivery.prepareRequested() { Issue.record("Replayed request") }
            run.safety = .call
            #expect(throws: Journal.Failure.ineligible) { try run.verifyStop(id) }
            let pending = try #require(try trial.journal.current())
            try #require(pending.transaction.step == .awaitingConfirmation)
            run.safety = .safe
            let stop = try run.verifyStop(pending.id)
            #expect(stop.check.candidate == trial.check.candidate)
        }
    }

    @Test(arguments: ["activity", "call", "changedCandidate", "obsolete", "expired", "early"])
    func deliveryRequiresFreshApprovalAndSafety(_ change: String) throws {
        try withPair { pair, _, new in
            let run = try Preparation(pair)
            let trial = run.trial
            let bridge = UpdateActivation(
                directory: trial.directory,
                key: SymmetricKey(size: .bits256),
                installed: trial.check.installed.revision
            )
            func publish() throws -> UpdateDelivery {
                try UpdateDelivery(
                    activation: bridge,
                    coordinator: run.coordinator,
                    from: trial.bootstrap,
                    installed: pair.old,
                    candidate: pair.new,
                    review: trial.review,
                    segment: .init(
                        build: trial.check.installed,
                        start: now.addingTimeInterval(-day)
                    ),
                    idle: { change != "activity" }
                )
            }
            if change == "early" {
                run.benchmark = .active(since: now.addingTimeInterval(1 - day))
                #expect(throws: Journal.Failure.ineligible) { try publish() }
                #expect(try bridge.current(at: now) == nil)
                return
            }
            let delivery = try publish()
            let offer = delivery.offer
            if change == "obsolete" {
                _ = try publish()
                #expect(throws: Journal.Failure.conflict) {
                    try bridge.request(.manual, expected: offer.id, at: now)
                }
            } else {
                _ = try bridge.request(.daily, expected: offer.id, at: now)
                switch change {
                case "activity":
                    #expect(throws: Journal.Failure.ineligible) { try delivery.prepareRequested() }
                case "call":
                    run.safety = .call
                    guard case .checked(let result) = try delivery.prepareRequested()
                    else { Issue.record("Call did not defer"); return }
                    #expect(result.report?.decision == .call)
                case "changedCandidate":
                    try new.write(Data([1]), "Resources/modified")
                    guard case .checked(let result) = try delivery.prepareRequested()
                    else { Issue.record("Unreviewed build"); return }
                    #expect(result.report?.decision == .unreviewed)
                default:
                    run.time = now.addingTimeInterval(60)
                    if let _ = try delivery.prepareRequested() { Issue.record("Expired request") }
                }
            }
            #expect(try trial.journal.current() == nil)
        }
    }

    @Test(arguments: [UpdateCadence.Trigger.manual, .daily])
    func aLateCallCanEndWithoutLosingTheUpdate(_ trigger: UpdateCadence.Trigger) throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            guard case .reserved(let token, _) = try run.prepare(trigger)
            else { Issue.record("Expected a reservation"); return }
            let trial = run.trial
            let reserved = try #require(try trial.journal.current())
            var id = token
            run.safety = .call
            for delay in [5.0, 10.0] {
                run.time = now.addingTimeInterval(delay)
                #expect(throws: Journal.Failure.ineligible) { try run.verifyStop(id) }
                let saved = try #require(try trial.journal.current())
                #expect(saved.id != id)
                #expect(saved.transaction.step == .awaitingConfirmation)
                #expect(saved.transaction.originalLaunch == trial.original)
                #expect(saved.sequence == reserved.sequence)
                #expect(saved.completed.isEmpty)
                #expect(throws: Journal.Failure.conflict) { try run.verifyStop(id) }
                id = saved.id
            }
            run.safety = .safe
            run.time = now.addingTimeInterval(15)
            let confirmation = try run.verifyStop(id)
            #expect(throws: Journal.Failure.conflict) { try run.verifyStop(id) }
            let stop = try #require(try trial.journal.current())
            #expect(stop.id == confirmation.id && stop.transaction.step == .stop)
            #expect(stop.sequence == reserved.sequence)
            let result = try trial.finish(stop, rollback: false)
            #expect(result.completed.count == 1)
            #expect(result.completed.first?.next.build == trial.check.candidate)
        }
    }

    @Test(arguments: ["pause", "capture", "unknown", "clock", "launch", "expiry", "tamper"])
    func retryAfterCallRequiresANewSafeObservation(_ change: String) throws {
        try withPair { pair, _, candidate in
            let run = try Preparation(pair)
            guard case .reserved(let id, _) = try run.prepare(.daily)
            else { Issue.record("Expected a reservation"); return }
            run.time = now.addingTimeInterval(10)
            run.safety = .call
            #expect(throws: Journal.Failure.ineligible) { try run.verifyStop(id) }
            let deferred = try #require(try run.trial.journal.current())
            run.time = now.addingTimeInterval(11)
            run.safety = .safe
            switch change {
            case "pause": run.paused = true
            case "capture": run.safety = .unsafeCapture
            case "unknown": run.safety = .uncertain
            case "clock": run.time = now.addingTimeInterval(9)
            case "launch": run.launch = UUID()
            case "expiry": run.time = now.addingTimeInterval(60)
            default: try candidate.write(Data([2]), "Resources/change")
            }
            if change == "tamper" {
                #expect(throws: UpdateIdentity.Failure.identityMismatch) {
                    try run.verifyStop(deferred.id)
                }
            } else {
                #expect(throws: Journal.Failure.ineligible) { try run.verifyStop(deferred.id) }
            }
            let saved = try #require(try run.trial.journal.current())
            #expect(saved.id != deferred.id && saved.completed.isEmpty)
            #expect(throws: Journal.Failure.conflict) { try run.verifyStop(deferred.id) }
        }
    }

    @Test(arguments: [true, false])
    func onlyOneTriggerReservesAndRestartReturnsTheSamePendingID(manualFirst: Bool) throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            let second = manualFirst ? UpdateCadence.Trigger.daily : .manual
            run.onObservation = { [unowned run] count in
                if count == 2 {
                    #expect(throws: UpdateCadence.Failure.busy) { try run.prepare(second) }
                }
                if count == 3 {
                    #expect(throws: Journal.Failure.busy) { try run.trial.journal.current() }
                }
            }
            guard
                case .reserved(let id, let outcome) = try run.prepare(
                    manualFirst ? .manual : .daily
                ),
                case .pending(let existing) = try run.prepare(second)
            else { Issue.record("Expected one reservation"); return }
            #expect(id == existing)
            #expect(try run.trial.journal.current()?.id == id)
            #expect(outcome.nextDaily == (manualFirst ? now : now.addingTimeInterval(day)))
            #expect(run.observations >= 3)
        }
    }

    @Test func neitherTriggerCanReserveDuringTheFirstDay() throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            run.benchmark = .active(since: now.addingTimeInterval(1 - day))
            for trigger in [UpdateCadence.Trigger.manual, .daily] {
                guard case .checked(let outcome) = try run.prepare(trigger)
                else { Issue.record("Expected protected benchmark"); return }
                #expect(outcome.report?.decision == .baseline)
                #expect(outcome.nextDaily == now.addingTimeInterval(1))
            }
            #expect(try run.trial.journal.current() == nil)
            run.time = now.addingTimeInterval(1)
            guard case .reserved = try run.prepare(.daily)
            else { Issue.record("Expected eligibility at the daily boundary"); return }
        }
    }

    @Test func changedSafetyIdentityOrExpiryCannotReserve() throws {
        for change in [
            "pause", "call", "unsafe", "schema", "launch", "baseline", "expiry", "bundle",
        ] {
            try withPair { pair, _, candidate in
                let run = try Preparation(pair)
                run.onObservation = { [unowned run] count in
                    if change == "bundle", count == 2 {
                        try candidate.write(Data([1]), "Resources/change")
                    }
                    guard count == 3 else { return }
                    switch change {
                    case "pause": run.paused = true
                    case "call": run.safety = .call
                    case "unsafe": run.safety = .unsafeCapture
                    case "schema": run.schema = nil
                    case "launch": run.launch = UUID()
                    case "baseline": run.benchmark = .active(since: now)
                    case "expiry": run.time = now.addingTimeInterval(60)
                    default: break
                    }
                }
                #expect(throws: Journal.Failure.ineligible) { try run.prepare(.daily) }
                #expect(try run.trial.journal.current() == nil)
                let state = try run.history.withExclusiveAccess { stored, _ in stored }
                #expect(state?.daily == .first)
                #expect(state?.delay == .retry(run.time.addingTimeInterval(300)))
            }
        }
    }

    @Test(arguments: [UpdateCadence.Trigger.manual, .daily], [true, false])
    func finalObservationCannotSubstituteEitherBundle(
        _ trigger: UpdateCadence.Trigger,
        replaceInstalled: Bool
    ) throws {
        try withPair { pair, installed, candidate in
            let run = try Preparation(pair)
            run.onObservation = { count in
                guard count == 4 else { return }
                let changed = replaceInstalled ? installed : candidate
                try changed.write(Data([1]), "Resources/change")
            }
            #expect(throws: UpdateIdentity.Failure.identityMismatch) { try run.prepare(trigger) }
            let pending = try #require(try run.trial.journal.current())
            #expect(pending.transaction.step == .awaitingConfirmation)
            #expect(pending.completed.isEmpty)
        }
    }

    @Test(arguments: [UpdateCadence.Trigger.manual, .daily])
    func preStopExpirySurvivesRestartAndClockReversal(_ trigger: UpdateCadence.Trigger) throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            let trial = run.trial
            guard case .reserved(let id, _) = try run.prepare(trigger)
            else { Issue.record("Expected reservation"); return }
            run.time = now.addingTimeInterval(60)
            #expect(throws: Journal.Failure.ineligible) { try run.verifyStop(id) }
            run.time = now.addingTimeInterval(59)
            let expired = try #require(try trial.journal.current())
            #expect(expired.id != id)
            #expect(expired.transaction.lastObservation == now.addingTimeInterval(60))
            #expect(throws: Journal.Failure.conflict) { try run.verifyStop(id) }
            #expect(throws: Journal.Failure.ineligible) { try run.verifyStop(expired.id) }
            #expect(throws: Journal.Failure.ineligible) {
                try trial.journal.reconcile(
                    expected: expired.id,
                    check: trial.check,
                    observation: trial.observe(run.time),
                    paused: false,
                    stoppedAtLastCapture: now,
                    rollbackSafe: true
                )
            }
            let recovered = try trial.finish(expired, rollback: true, expireAt: .stop)
            let change = try #require(recovered.completed.first)
            #expect(recovered.transaction.step == .rolledBack(change))
            #expect(change.next.build == trial.check.installed)
            #expect(recovered.sequence?.installed == 4 && recovered.sequence?.highWater == 6)
        }
    }

    @Test(arguments: [UpdateCadence.Trigger.manual, .daily])
    func stopRequiresFreshSafetyLaunchTimeAndIdentity(_ trigger: UpdateCadence.Trigger) throws {
        for change in [
            "pause", "call", "unsafe", "unknown", "schema", "launch", "baseline", "clock", "bundle",
        ] {
            try withPair { pair, _, candidate in
                let run = try Preparation(pair)
                guard case .reserved(let id, _) = try run.prepare(trigger)
                else { Issue.record("Expected reservation"); return }
                let before = try run.history.withExclusiveAccess { state, _ in state }
                #expect(throws: Journal.Failure.conflict) { try run.verifyStop(UUID()) }
                run.onObservation = { [unowned run] _ in
                    switch change {
                    case "pause": run.paused = true
                    case "call": run.safety = .call
                    case "unsafe": run.safety = .unsafeCapture
                    case "unknown": run.safety = .uncertain
                    case "schema": run.schema = nil
                    case "launch": run.launch = UUID()
                    case "baseline": run.benchmark = .active(since: now)
                    case "clock": run.time = now.addingTimeInterval(-1)
                    default: try candidate.write(Data([2]), "Resources/change")
                    }
                }
                if change == "bundle" {
                    #expect(throws: UpdateIdentity.Failure.identityMismatch) {
                        try run.verifyStop(id)
                    }
                } else {
                    #expect(throws: Journal.Failure.ineligible) { try run.verifyStop(id) }
                }
                let after = try run.history.withExclusiveAccess { state, _ in state }
                #expect(before == after)
                let pending = try #require(try run.trial.journal.current())
                #expect(pending.id != id && pending.transaction.step == .awaitingConfirmation)
            }
        }
    }

    @Test func stopSamplesSafetyAfterSignatureInspection() throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            guard case .reserved(let id, _) = try run.prepare(.manual)
            else { Issue.record("Expected reservation"); return }
            let identity = UpdateIdentity(check: { url in
                run.safety = .call
                return signed(url)
            })
            let gate = Gate(
                channel: run.gate.channel,
                publicKey: run.gate.publicKey,
                identity: identity
            )
            let coordinator = UpdateCoordinator(
                directory: run.trial.directory,
                key: run.trial.key,
                assessment: gate,
                now: run.coordinator.now,
                observe: run.coordinator.observe
            )
            #expect(throws: Journal.Failure.ineligible) {
                try coordinator.verifyBeforeStop(
                    expected: id,
                    installed: pair.old,
                    candidate: pair.new
                )
            }
            #expect(run.safety == .call)
            #expect(try run.trial.journal.current()?.transaction.step == .awaitingConfirmation)
        }
    }

    @Test(arguments: [true, false])
    func interruptedStopCannotAdvanceAfterClockReversal(busy: Bool) throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            let trial = run.trial
            guard case .reserved(let id, _) = try run.prepare(.daily)
            else { Issue.record("Expected reservation"); return }
            let lock = open(
                trial.directory.appendingPathComponent("updates.lock").path,
                O_RDWR | O_CLOEXEC | O_NOFOLLOW
            )
            try #require(lock >= 0)
            defer { close(lock) }
            run.onObservation = { [unowned run] _ in
                let provisional = try #require(try trial.journal.current())
                try #require(provisional.transaction.step == .awaitingConfirmation)
                if busy {
                    try #require(flock(lock, LOCK_EX | LOCK_NB) == 0)
                    run.time = now.addingTimeInterval(60)
                } else {
                    _ = try trial.journal.reconcile(
                        expected: provisional.id,
                        check: trial.check,
                        observation: trial.observe(now, safety: .uncertain),
                        paused: false
                    )
                }
            }
            if busy {
                #expect(throws: UpdateCadence.Failure.busy) { try run.verifyStop(id) }
            } else {
                #expect(throws: Journal.Failure.conflict) { try run.verifyStop(id) }
            }
            if busy { try #require(flock(lock, LOCK_UN) == 0) }
            run.time = now.addingTimeInterval(59)
            let saved = try #require(try trial.journal.current())
            #expect(throws: Journal.Failure.conflict) { try run.verifyStop(saved.id) }
            let result = try trial.journal.reconcile(
                expected: saved.id,
                check: trial.check,
                observation: trial.observe(run.time),
                paused: false,
                stoppedAtLastCapture: now,
                rollbackSafe: true
            )
            #expect(result.transaction.step == (busy ? .relaunch : .needsAttention))
        }
    }

    @Test func reconciliationDuringFinalObservationInvalidatesTheReservation() throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            run.onObservation = { [unowned run] count in
                guard count == 4 else { return }
                let trial = run.trial
                let stop = try #require(try trial.journal.current())
                try #require(stop.transaction.step == .awaitingConfirmation)
                let blocked = try trial.journal.reconcile(
                    expected: stop.id,
                    check: trial.check,
                    observation: trial.observe(now, safety: .uncertain),
                    paused: false
                )
                #expect(blocked.id != stop.id)
                #expect(blocked.transaction.step == .needsAttention)
            }
            #expect(throws: Journal.Failure.conflict) { try run.prepare(.manual) }
            #expect(run.observations == 4)
            #expect(try run.trial.journal.current()?.transaction.step == .needsAttention)
        }
    }

    @Test(arguments: [UpdateCadence.Trigger.manual, .daily])
    func expiryAfterCommitSurvivesClockReversalAndAllowsRecovery(
        _ trigger: UpdateCadence.Trigger
    ) throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            let trial = run.trial
            var original: UUID?
            run.onObservation = { [unowned run] count in
                guard count == 4 else { return }
                original = try trial.journal.current()?.id
                run.time = now.addingTimeInterval(60)
            }
            guard case .pending(let id) = try run.prepare(trigger)
            else { Issue.record("Expired reservation must require recovery"); return }

            run.time = now.addingTimeInterval(59)
            func reconcile(_ token: UUID) throws -> Journal.Checkpoint {
                try trial.journal.reconcile(
                    expected: token,
                    check: trial.check,
                    observation: trial.observe(run.time),
                    paused: false,
                    stoppedAtLastCapture: now,
                    rollbackSafe: true
                )
            }
            #expect(throws: Journal.Failure.ineligible) { try reconcile(id) }
            let stale = try #require(original)
            #expect(throws: Journal.Failure.conflict) { try reconcile(stale) }
            guard case .pending(let retry) = try run.prepare(trigger)
            else { Issue.record("Expected pending recovery after restart"); return }
            #expect(retry == id)
            let stop = try #require(try trial.journal.current())
            try #require(stop.id == id && stop.transaction.step == .stop)
            #expect(stop.transaction.lastObservation == now.addingTimeInterval(60))
            #expect(stop.sequence?.highWater == 6)
            let recovered = try trial.finish(stop, rollback: true, expireAt: .stop)
            let change = try #require(recovered.completed.first)
            #expect(recovered.transaction.step == .rolledBack(change))
            #expect(change.next.build == trial.check.installed)
            #expect(recovered.sequence == stop.sequence)
        }
    }

    @Test(arguments: [UpdateCadence.Trigger.manual, .daily], [true, false])
    func interruptedFinalConfirmationCannotAuthorizeExchange(
        _ trigger: UpdateCadence.Trigger,
        busy: Bool
    ) throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            let trial = run.trial
            let lock = open(
                trial.directory.appendingPathComponent("updates.lock").path,
                O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,
                0o600
            )
            try #require(lock >= 0)
            defer { close(lock) }
            var original: UUID?
            run.onObservation = { [unowned run] count in
                guard count == 4 else { return }
                let pending = try #require(try trial.journal.current())
                original = pending.id
                run.time = now.addingTimeInterval(60)
                if busy {
                    try #require(flock(lock, LOCK_EX | LOCK_NB) == 0)
                } else {
                    let bounded = Journal(
                        directory: trial.directory,
                        key: trial.key,
                        assessment: run.gate,
                        maximumBytes: 64 * 1024
                    )
                    _ = try bounded.validateStop(
                        expected: pending.id,
                        at: run.time,
                        safety: .uncertain
                    )
                    Issue.record("Expected insufficient journal capacity")
                }
            }
            if busy {
                #expect(throws: UpdateCadence.Failure.busy) { try run.prepare(trigger) }
                try #require(flock(lock, LOCK_UN) == 0)
            } else {
                #expect(throws: Journal.Failure.unavailable) { try run.prepare(trigger) }
            }
            run.time = now.addingTimeInterval(59)
            guard case .pending(let id) = try run.prepare(trigger)
            else { Issue.record("Expected interrupted reservation"); return }
            #expect(id == original)
            let result = try trial.journal.reconcile(
                expected: id,
                check: trial.check,
                observation: trial.observe(run.time),
                paused: false,
                stoppedAtLastCapture: now,
                rollbackSafe: busy
            )
            #expect(result.transaction.step == (busy ? .relaunch : .needsAttention))
            #expect(result.sequence?.highWater == 6)
            #expect(result.completed.isEmpty)
        }
    }

    @Test func reservationSurvivesAnInterruptedCadenceCommit() throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            let file = run.trial.directory.appendingPathComponent("cadence.sealed")
            let saved = try Data(contentsOf: file)
            run.onObservation = { count in
                guard count == 3 else { return }
                let output = try FileHandle(forWritingTo: file)
                defer { try? output.close() }
                try output.truncate(atOffset: 0)
                try output.write(contentsOf: saved)
            }
            #expect(throws: Journal.Failure.conflict) { try run.prepare(.daily) }
            let stop = try #require(try run.trial.journal.current())
            guard case .pending(let id) = try run.prepare(.manual)
            else { Issue.record("Expected recovery of pending reservation"); return }
            #expect(id == stop.id)
            #expect(stop.transaction.step == .awaitingConfirmation)
            #expect(throws: Journal.Failure.conflict) { try run.verifyStop(id) }
            #expect(stop.sequence?.highWater == 6)
            #expect(run.observations == 3)
        }
    }

    @Test func rollbackRequiresTheRecoveredLaunchAndANewerReview() throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            _ = try run.prepare(.daily)
            let stop = try #require(try run.trial.journal.current())
            let recovered = try run.trial.finish(stop, rollback: true)
            let segment = try #require(recovered.completed.first?.next)
            run.time = now.addingTimeInterval(2)
            run.launch = try #require(recovered.transaction.activeLaunch)
            let origin = Journal.Origin.continuing(expected: recovered.id)
            #expect(throws: Journal.Failure.conflict) {
                try run.prepare(.manual, from: .continuing(expected: stop.id), segment: segment)
            }
            guard
                case .checked(let replay) = try run.prepare(.manual, from: origin, segment: segment)
            else { Issue.record("Expected replay rejection"); return }
            #expect(replay.report?.decision == .replay)
            let next = try run.prepare(
                .manual,
                from: origin,
                segment: segment,
                review: pair.review(target: 7)
            )
            guard case .reserved(let id, let outcome) = next else {
                Issue.record("Expected new reservation"); return
            }
            let record = try #require(try run.trial.journal.current())
            #expect(record.id == id)
            #expect(record.completed == recovered.completed)
            #expect(record.sequence?.installed == 4)
            #expect(record.sequence?.highWater == 7)
            #expect(outcome.nextDaily == now.addingTimeInterval(day))
        }
    }
}

@Suite
struct UpdateSupervisorTests {
    private func fixture(_ body: (Preparation, UpdateProducer, URL) throws -> Void) throws {
        try withPair { pair, old, new in
            for (var app, number) in [(old, "4"), (new, "6")] {
                app.info["RecallUpdateChannel"] = "stable"
                app.info["RecallUpdateReviewKey"] = pair.key.publicKey.rawRepresentation
                    .base64EncodedString()
                app.info["RecallUpdateSequence"] = number
                try app.save()
            }
            let run = try Preparation(pair)
            let installed = run.trial.directory.appendingPathComponent("Current.app")
            try FileManager.default.copyItem(at: pair.old, to: installed)
            try body(run, UpdateProducer(assessment: run.gate, now: { run.time }), installed)
        }
    }

    @Test func producerPublishesOnlyExactReviewedEnrolledPairOnce() throws {
        try withPair { pair, _, _ in
            let run = try Preparation(pair)
            let producer = UpdateProducer(assessment: run.gate, now: { now })
            #expect(throws: UpdateIdentity.Failure.identityMismatch) {
                try producer.stage(
                    installed: pair.old,
                    candidate: pair.new,
                    review: run.trial.review,
                    in: run.trial.directory
                )
            }
        }
        try fixture { run, producer, installed in
            let trial = run.trial
            let folder = trial.directory.appendingPathComponent("pending-update")
            let pair = trial.pair
            let payload = try producer.proposal(
                installed: installed,
                candidate: pair.new,
                installedSequence: 4,
                candidateSequence: 6,
                issuedAt: epoch - 10,
                expiresAt: epoch + 60
            )
            let review = Gate.SignedReview(
                payload: payload,
                signature: try pair.key.signature(for: payload.signingBytes())
            )
            func publish(_ approval: Gate.SignedReview) throws {
                try producer.stage(
                    installed: installed,
                    candidate: pair.new,
                    review: approval,
                    in: trial.directory
                )
            }
            for invalid in [
                try pair.review(source: 5), try pair.review(target: 4), try pair.review(target: 7),
                try pair.review(channel: "other"), try pair.review(expires: epoch),
                Gate.SignedReview(payload: payload, signature: Data(repeating: 0, count: 64)),
            ] {
                #expect(throws: (any Error).self) { try publish(invalid) }
                #expect(!FileManager.default.fileExists(atPath: folder.path))
            }
            try publish(review)
            let stage = try UpdateStage(in: folder, assessment: run.gate)
            #expect(throws: Journal.Failure.conflict) {
                try publish(pair.review(expires: epoch + 65))
            }
            try stage.validate()
            #expect(try pair.identity.inspect(bundle: stage.candidate) == payload.candidate)
            #expect(try trial.journal.current() == nil)
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: trial.directory.path).allSatisfy
                { !$0.hasPrefix(".pending-") }
            )
        }
    }

    @Test(
        arguments: [UpdateActivation.Trigger.manual, .daily],
        [
            "success", "health", "launch", "interrupted", "expiry", "busy", "ambiguous", "replaced",
            "metadata", "tamper", "notIdle", "pause", "uncertain", "rollbackStop", "expiredRequest",
            "recheckCrash",
        ]
    )
    func supervisedSwitch(_ trigger: UpdateActivation.Trigger, _ path: String) throws {
        try fixture { run, producer, installed in
            let trial = run.trial
            let pair = trial.pair
            let old = trial.check.installed
            let new = trial.check.candidate
            let segment = Transaction.Segment(build: old, start: now.addingTimeInterval(-day))
            var activation = UpdateActivation(
                directory: trial.directory,
                key: SymmetricKey(size: .bits256),
                installed: old.revision
            )
            try producer.stage(
                installed: installed,
                candidate: pair.new,
                review: path == "expiredRequest"
                    ? try pair.review(expires: epoch + 600) : trial.review,
                in: trial.directory
            )
            var stops: [UUID] = []
            var launches: [UUID] = []
            var firstCapture = now
            var lastCapture = now
            var idle = true
            var blocked = ""
            var supervisor: UpdateSupervisor {
                UpdateSupervisor(
                    coordinator: run.coordinator,
                    activation: activation,
                    idle: { idle },
                    readiness: { requested, _ in
                        try #require(requested == trigger)
                        return .init(
                            authorized: blocked != "authority",
                            writesIdle: blocked != "write",
                            exclusionsReady: blocked != "exclusion",
                            fallbackReady: blocked != "fallback"
                        )
                    },
                    stop: { id in
                        try #require(id == (launches.last ?? trial.original))
                        if stops.isEmpty { lastCapture = run.time }
                        stops.append(id)
                        if path == "ambiguous" || (path == "rollbackStop" && stops.count > 1) {
                            throw Journal.Failure.unavailable
                        }
                        run.runtime = .stopped
                    },
                    stoppedSource: { (trial.original, lastCapture) },
                    launch: { build, id in
                        try #require(run.runtime == .stopped)
                        try #require(try pair.identity.inspect(bundle: installed) == build)
                        if path == "launch", build == new {
                            throw Transaction.LaunchFailure.notStarted
                        }
                        launches.append(id)
                        run.runtime = .running(build: build, launchID: id)
                        firstCapture = run.time.addingTimeInterval(0.25)
                    },
                    health: { id in
                        try #require(id == launches.last)
                        return .init(
                            launchID: id,
                            firstCapture: firstCapture,
                            searchPassed: !["health", "rollbackStop"].contains(path)
                                || launches.count > 1,
                            mcpPassed: true
                        )
                    }
                )
            }
            func proveNext(
                _ saved: Journal.Checkpoint,
                segment: Transaction.Segment,
                recovered: Bool
            ) throws {
                func handoff(_ candidate: URL, _ review: Gate.SignedReview) throws -> URL {
                    try producer.stageNext(
                        candidate: candidate,
                        review: review,
                        in: trial.directory,
                        key: trial.key,
                        expected: saved.id
                    )
                }
                #expect(throws: Journal.Failure.conflict) { try handoff(pair.new, trial.review) }
                try staged { next in
                    var app = next
                    app.info["RecallRevision"] = String(repeating: "c", count: 40)
                    app.info["RecallUpdateChannel"] = "stable"
                    app.info["RecallUpdateReviewKey"] = pair.key.publicKey.rawRepresentation
                        .base64EncodedString()
                    app.info["RecallUpdateSequence"] = "7"
                    try app.save()
                    let payload = try producer.proposal(
                        installed: installed,
                        candidate: app.root,
                        installedSequence: recovered ? 4 : 6,
                        candidateSequence: 7,
                        issuedAt: epoch,
                        expiresAt: epoch + 900
                    )
                    let review = Gate.SignedReview(
                        payload: payload,
                        signature: try pair.key.signature(for: payload.signingBytes())
                    )
                    let retained = try handoff(app.root, review)
                    let archive = try UpdateStage(in: retained, assessment: run.gate)
                    #expect(
                        try pair.identity.inspect(bundle: archive.candidate)
                            == (recovered ? new : old)
                    )
                    #expect(try pair.identity.inspect(bundle: installed) == segment.build)
                    let session = trial.directory.appendingPathComponent("second")
                    try #require(mkdir(session.path, 0o700) == 0)
                    activation = UpdateActivation(
                        directory: session,
                        key: SymmetricKey(size: .bits256),
                        installed: segment.build.revision
                    )
                    let nextDelivery = try supervisor.offer(
                        from: .continuing(expected: saved.id),
                        segment: segment
                    )
                    if let _ = try nextDelivery.prepareRequested() {
                        Issue.record("Unexpected renewed request")
                    }
                    _ = try activation.request(
                        .manual,
                        expected: nextDelivery.offer.id,
                        at: run.time
                    )
                    guard case .reserved = try nextDelivery.prepareRequested() else {
                        throw Journal.Failure.ineligible
                    }
                    let reserved = try #require(try trial.journal.current())
                    #expect(reserved.completed == saved.completed)
                    #expect(reserved.sequence?.highWater == 7)
                }
            }
            let delivery = try supervisor.offer(from: trial.bootstrap, segment: segment)
            if let _ = try delivery.prepareRequested() {
                Issue.record("Unrequested offer was activated")
            }
            _ = try activation.request(trigger, expected: delivery.offer.id, at: now)
            guard case .reserved(let id, _) = try delivery.prepareRequested() else {
                throw Journal.Failure.ineligible
            }
            run.safety = .call
            #expect(throws: Journal.Failure.ineligible) { try supervisor.advance(expected: id) }
            let deferred = try #require(try trial.journal.current())
            try #require(deferred.transaction.deferredForCallAt == now && stops.isEmpty)
            run.safety = .safe
            run.time.addTimeInterval(2)
            let eligible = run.time
            run.time.addTimeInterval(1)
            var resume = deferred.id
            if path == "recheckCrash" {
                let pending = try trial.journal.recheckStop(expected: resume)
                try #require(pending.transaction.step == .awaitingConfirmation && stops.isEmpty)
                resume = pending.id
            }
            if path == "pause" || path == "uncertain" {
                run.paused = path == "pause"
                run.safety = run.paused ? .safe : .uncertain
                #expect(throws: Journal.Failure.ineligible) {
                    try supervisor.advance(expected: resume)
                }
                let held = try #require(try trial.journal.current())
                try #require(held.transaction.step == .awaitingConfirmation && stops.isEmpty)
                resume = held.id
                run.paused = false
                run.safety = .safe
            }
            if path == "expiredRequest" {
                run.time = now.addingTimeInterval(301)
                #expect(throws: Journal.Failure.ineligible) {
                    try supervisor.advance(expected: resume)
                }
                let held = try #require(try trial.journal.current())
                try #require(held.stopIntent == nil && stops.isEmpty)
                #expect(throws: Journal.Failure.conflict) {
                    try supervisor.offer(from: .continuing(expected: held.id), segment: segment)
                }
                let cancelled = try supervisor.cancelBeforeDispatch(expected: held.id)
                try #require(
                    cancelled.transaction.step == .cancelled && cancelled.completed.isEmpty
                )
                #expect(cancelled.sequence?.highWater == 6 && cancelled.sequence?.installed == 4)
                #expect(throws: Journal.Failure.conflict) {
                    try supervisor.advance(expected: held.id)
                }
                try proveNext(cancelled, segment: segment, recovered: true)
                #expect(stops.isEmpty && launches.isEmpty)
                return
            }
            if path == "busy" {
                blocked = "write"
                #expect(throws: Journal.Failure.ineligible) {
                    try supervisor.advance(expected: resume)
                }
                let held = try #require(try trial.journal.current())
                try #require(
                    held.confirmedLaunch == trial.original && held.stopIntent == nil
                        && stops.isEmpty
                )
                resume = held.id
                blocked = ""
            }
            if path == "ambiguous" {
                #expect(throws: Journal.Failure.unavailable) {
                    try supervisor.advance(expected: resume)
                }
                let uncertain = try #require(try trial.journal.current())
                try #require(uncertain.stopIntent == true)
                #expect(throws: UpdateSupervisor.Hold.uncertainStop) {
                    try supervisor.advance(expected: uncertain.id)
                }
                #expect(throws: Journal.Failure.conflict) {
                    try supervisor.cancelBeforeDispatch(expected: uncertain.id)
                }
                #expect(stops == [trial.original] && launches.isEmpty)
                return
            }
            if path == "metadata" {
                let file = trial.directory.appendingPathComponent("pending-update/review.json")
                try pair.review(expires: epoch + 70).encodedForStaging().write(to: file)
                #expect(throws: Journal.Failure.conflict) {
                    try supervisor.advance(expected: resume)
                }
                #expect(stops.isEmpty && launches.isEmpty)
                return
            }
            if path == "tamper" {
                let file = trial.directory.appendingPathComponent(
                    "pending-update/Alternate.app/Contents/extra"
                )
                try Data([1]).write(to: file)
                #expect(throws: UpdateIdentity.Failure.identityMismatch) {
                    try supervisor.advance(expected: resume)
                }
                #expect(stops.isEmpty && launches.isEmpty)
                return
            }
            if path == "notIdle" && trigger == .daily {
                idle = false
                #expect(throws: Journal.Failure.ineligible) {
                    try supervisor.advance(expected: resume)
                }
                let held = try #require(try trial.journal.current())
                try #require(held.stopIntent == nil && stops.isEmpty)
                resume = held.id
                idle = true
            }
            if path == "replaced" {
                _ = try activation.offer(
                    candidate: new.revision,
                    nextDaily: run.time,
                    at: run.time,
                    expires: run.time.addingTimeInterval(10)
                )
                #expect(throws: Journal.Failure.ineligible) {
                    try supervisor.advance(expected: resume)
                }
                #expect(stops.isEmpty && launches.isEmpty)
                return
            }
            var step = try supervisor.advance(expected: resume)
            try #require(step.transaction.step == .exchange && stops == [trial.original])
            #expect(throws: Journal.Failure.conflict) {
                try supervisor.advance(expected: deferred.id)
            }
            for reason in ["authority", "write", "exclusion", "fallback"] {
                blocked = reason
                #expect(throws: Journal.Failure.ineligible) {
                    try supervisor.advance(expected: step.id)
                }
            }
            blocked = ""
            run.paused = true
            #expect(throws: Journal.Failure.ineligible) {
                try supervisor.advance(expected: step.id)
            }
            run.paused = false
            for unsafe in [Transaction.Safety.uncertain, .unsafeCapture, .call] {
                run.safety = unsafe
                #expect(throws: Journal.Failure.ineligible) {
                    try supervisor.advance(expected: step.id)
                }
            }
            run.safety = .safe
            #expect(try pair.identity.inspect(bundle: installed) == old)
            if path == "interrupted" {
                let alternate = trial.directory.appendingPathComponent(
                    "pending-update/Alternate.app"
                )
                try #require(renamex_np(installed.path, alternate.path, UInt32(RENAME_SWAP)) == 0)
            }
            if path == "expiry" { run.time = now.addingTimeInterval(60) }
            for _ in 0..<9 where step.completed.isEmpty {
                if path == "rollbackStop" && step.transaction.step == .stopForRollback {
                    #expect(throws: Journal.Failure.unavailable) {
                        try supervisor.advance(expected: step.id)
                    }
                    let uncertain = try #require(try trial.journal.current())
                    #expect(throws: UpdateSupervisor.Hold.uncertainStop) {
                        try supervisor.advance(expected: uncertain.id)
                    }
                    #expect(stops.count == 2)
                    run.runtime = .stopped
                    step = try supervisor.advance(expected: uncertain.id)
                    try #require(step.transaction.step == .restore)
                    continue
                }
                run.time.addTimeInterval(1)
                step = try supervisor.advance(expected: step.id)
            }
            let saved = try #require(try trial.journal.current())
            let transition = try #require(saved.completed.first)
            let recovered = ["health", "launch", "expiry", "rollbackStop"].contains(path)
            #expect(saved.completed.count == 1 && saved.id == step.id)
            #expect(transition.previous == segment && transition.lastCapture == lastCapture)
            #expect(transition.next == .init(build: recovered ? old : new, start: firstCapture))
            #expect(try pair.identity.inspect(bundle: installed) == transition.next.build)
            #expect(saved.sequence?.highWater == 6)
            #expect(saved.sequence?.installed == (recovered ? 4 : 6))
            #expect(launches.count == (["health", "rollbackStop"].contains(path) ? 2 : 1))
            #expect(stops.count == launches.count)
            if !recovered {
                #expect(run.time.timeIntervalSince(eligible) == 4)
                #expect(transition.captureGap == 2.25)
            }
            if path == "health" || path == "success" {
                try proveNext(saved, segment: transition.next, recovered: recovered)
            }
        }
    }
}
