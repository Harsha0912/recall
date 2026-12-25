#if DEBUG
    import CryptoKit
    import Darwin
    import Foundation
    import Testing

    @testable import RecallKit

    final class SignedPairSupervisor {
        private enum Interruption: Error { case afterExchange }
        private typealias Tx = UpdateTransaction
        private typealias Failure = UpdateJournal.Failure
        private let folder: URL
        private let old: UpdateBuild
        private let new: UpdateBuild
        private let key = SymmetricKey(size: .bits256)
        private let signer = Curve25519.Signing.PrivateKey()
        private let baseline = Date(timeIntervalSince1970: 1_800_000_000)
        private var now: Date
        private var runtime: Tx.Runtime
        private var safety = Tx.Safety.safe
        private var exchanges = 0

        init(folder: URL, old: UpdateBuild, new: UpdateBuild) {
            self.folder = folder
            self.old = old
            self.new = new
            now = baseline.addingTimeInterval(86_400)
            runtime = .running(build: old, launchID: UUID())
        }

        private var installed: URL { folder.appendingPathComponent("Current.app") }
        private var candidate: URL { folder.appendingPathComponent("Alternate.app") }
        private var assessment: UpdateAssessment {
            UpdateAssessment(
                channel: "trial",
                publicKey: signer.publicKey,
                identity: .verificationFixtures()
            )
        }
        private var journal: UpdateJournal {
            UpdateJournal(directory: folder, key: key, assessment: assessment)
        }
        private var coordinator: UpdateCoordinator {
            UpdateCoordinator(
                directory: folder,
                key: key,
                assessment: assessment,
                now: { self.now },
                observe: {
                    .init(
                        benchmark: .active(since: self.baseline),
                        paused: false,
                        safety: self.safety,
                        schema: self.old.schema,
                        runtime: self.runtime
                    )
                }
            )
        }

        private func review(_ sequence: UInt64) throws -> UpdateAssessment.SignedReview {
            let payload = UpdateAssessment.Review(
                channel: assessment.channel,
                installed: old,
                candidate: new,
                installedSequence: 1,
                candidateSequence: sequence,
                issuedAt: Int64(baseline.timeIntervalSince1970),
                expiresAt: Int64(baseline.timeIntervalSince1970) + 90_000
            )
            return try .init(
                payload: payload,
                signature: signer.signature(for: payload.signingBytes())
            )
        }

        private func reserve(
            _ trigger: UpdateActivation.Trigger,
            from origin: UpdateJournal.Origin,
            segment: Tx.Segment,
            sequence: UInt64,
            due: Date
        ) throws -> UUID {
            let session = folder.appendingPathComponent(trigger.rawValue, isDirectory: true)
            try #require(mkdir(session.path, 0o700) == 0)
            let sessionKey = SymmetricKey(size: .bits256)
            var bridge: UpdateActivation {
                UpdateActivation(directory: session, key: sessionKey, installed: old.revision)
            }
            let app = bridge
            let envelope = try review(sequence).encodedForStaging()
            let file = folder.appendingPathComponent("review.json")
            try envelope.write(to: file, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: file) }
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: file.path
            )
            func publish() throws -> UpdateDelivery {
                let stage = try UpdateStage(in: folder, assessment: coordinator.assessment)
                return try UpdateDelivery(
                    activation: bridge,
                    coordinator: coordinator,
                    from: origin,
                    installed: installed,
                    candidate: stage.candidate,
                    review: stage.review,
                    segment: segment,
                    validateStage: stage.validate,
                    idle: { trigger == .daily }
                )
            }
            if trigger == .daily {
                let first = try publish()
                _ = try app.request(.daily, expected: first.offer.id, at: now)
                safety = .call
                guard case .checked(let result) = try first.prepareRequested() else {
                    throw Failure.conflict
                }
                try #require(result.report?.decision == .call && result.nextDaily == due)
                try #require(try journal.current() == nil)
                safety = .safe
                let waiting = try publish()
                try #require(waiting.offer.nextDaily == due)
                #expect(throws: Failure.ineligible) {
                    try app.request(.daily, expected: waiting.offer.id, at: now)
                }
                now = due
                try #require(try app.current(at: now) == nil)
            }
            let delivery = try publish()
            let offer = try #require(try app.current(at: now))
            try #require(offer == delivery.offer && offer.candidate == new.revision)
            try #require(offer.nextDaily == due)
            _ = try app.request(trigger, expected: offer.id, at: now)
            guard case .reserved(let token, let result) = try delivery.prepareRequested() else {
                throw Failure.ineligible
            }
            try #require(result.report?.decision == .eligible(sequence: sequence))
            try #require(
                result.nextDaily == (trigger == .daily ? due.addingTimeInterval(86_400) : due)
            )
            if let _ = try delivery.prepareRequested() { throw Failure.conflict }
            try #require(try bridge.current(at: now) == nil)
            return token
        }

        private func confirmAfterCall(_ token: UUID) throws -> UUID {
            func confirm(_ id: UUID) throws -> UUID {
                try coordinator.verifyBeforeStop(
                    expected: id,
                    installed: installed,
                    candidate: candidate
                ).id
            }
            safety = .call
            #expect(throws: Failure.ineligible) { try confirm(token) }
            let pending = try #require(try journal.current())
            try #require(pending.transaction.step == .awaitingConfirmation)
            try #require(
                pending.transaction.deferredForCallAt == now && pending.confirmedLaunch == nil
            )
            safety = .safe
            now.addTimeInterval(1)
            #expect(throws: Failure.conflict) { try confirm(token) }
            return try confirm(pending.id)
        }

        private func host(rollback: Bool) -> UpdateHost {
            UpdateHost(
                coordinator: coordinator,
                installed: installed,
                candidate: candidate,
                exchange: {
                    try #require(
                        renamex_np(self.installed.path, self.candidate.path, UInt32(RENAME_SWAP))
                            == 0
                    )
                    self.exchanges += 1
                    if self.exchanges == 1 { throw Interruption.afterExchange }
                },
                launch: { self.runtime = .running(build: $0, launchID: $1) },
                stopForRollback: { id in
                    try #require(self.runtime == .running(build: self.new, launchID: id))
                    self.runtime = .stopped
                },
                health: { id in
                    let failed = rollback && self.runtime == .running(build: self.new, launchID: id)
                    return .init(
                        launchID: id,
                        firstCapture: self.now,
                        searchPassed: true,
                        mcpPassed: !failed
                    )
                },
                rollbackSafe: { $0 == self.old && self.old.schema == self.new.schema }
            )
        }

        private func finish(_ confirmed: UUID, rollback: Bool) throws -> UpdateJournal.Checkpoint {
            guard case .running(let build, let launch) = runtime, build == old else {
                throw Failure.conflict
            }
            runtime = .stopped
            let capture = now
            var saved = try host(rollback: rollback).advance(
                expected: confirmed,
                lastCapture: capture,
                stoppedLaunch: launch
            )
            let steps: [Tx.Step] =
                [.exchange, .launch, .verify]
                + (rollback ? [.stopForRollback, .restore, .relaunch, .verifyRecovery] : [])
            for step in steps {
                try #require(saved.transaction.step == step)
                now.addTimeInterval(1)
                if rollback && step == .exchange {
                    #expect(throws: Interruption.afterExchange) {
                        try host(rollback: rollback).advance(expected: saved.id)
                    }
                    let reopened = try #require(try journal.current())
                    try #require(reopened.id == saved.id && reopened.transaction.step == .exchange)
                    _ = try assessment.identity.verify(bundle: installed, approved: new)
                    saved = reopened
                }
                saved = try host(rollback: rollback).advance(expected: saved.id)
            }
            let change = try #require(saved.completed.last)
            try #require(change.lastCapture == capture && change.next.start == now)
            try #require(change.next.build == (rollback ? old : new))
            try #require(change.containsPreviousInterval(from: change.previous.start, to: capture))
            try #require(!change.containsPreviousInterval(from: change.previous.start, to: now))
            try #require(
                saved.transaction.step == (rollback ? Tx.Step.rolledBack(change) : .updated(change))
            )
            #expect(throws: Failure.conflict) {
                try host(rollback: rollback).advance(expected: confirmed)
            }
            return saved
        }

        func run() throws {
            let cadence = UpdateCadenceHistory(directory: folder, key: key, assessment: assessment)
            try cadence.bootstrap(at: baseline)
            guard case .running(_, let launch) = runtime else { throw Failure.ineligible }
            let origin = UpdateJournal.Origin.bootstrap(
                history: .init(installedSequence: 1, highWater: 1, lastObserved: baseline),
                launchID: launch
            )
            let start = Tx.Segment(build: old, start: baseline)
            let due = now.addingTimeInterval(300)
            let daily = try reserve(.daily, from: origin, segment: start, sequence: 2, due: due)
            let restored = try finish(confirmAfterCall(daily), rollback: true)
            let first = try #require(restored.completed.first)
            try #require(first.previous == start && first.candidate == new && first.captureGap == 7)
            try #require(restored.sequence?.installed == 1 && restored.sequence?.highWater == 2)
            let manual = try reserve(
                .manual,
                from: .continuing(expected: restored.id),
                segment: first.next,
                sequence: 3,
                due: due.addingTimeInterval(86_400)
            )
            let final = try finish(confirmAfterCall(manual), rollback: false)
            let reopened = try #require(try journal.current())
            try #require(reopened.id == final.id && reopened.completed.count == 2 && exchanges == 3)
            try #require(
                reopened.completed.first == first && reopened.completed.last?.previous == first.next
            )
            try #require(
                reopened.completed.last?.captureGap == 3 && reopened.sequence?.installed == 3
            )
            let dailyState = try cadence.withExclusiveAccess { state, _ in state?.daily }
            try #require(dailyState == .checked(due))
            let evidence = reopened.completed.map { transition in
                [
                    "from": transition.previous.build.revision,
                    "to": transition.next.build.revision,
                    "candidate": transition.candidate.revision,
                    "lastCapture": String(transition.lastCapture.timeIntervalSince1970),
                    "firstCapture": String(transition.next.start.timeIntervalSince1970),
                    "gapSeconds": String(transition.captureGap),
                ]
            }
            let data = try JSONEncoder().encode(evidence)
            print("SYNTHETIC_SUPERVISOR_V1 " + String(decoding: data, as: UTF8.self))
        }
    }
#endif
