import CryptoKit
import Darwin
import Foundation

struct UpdateJournal {
    enum Failure: Error {
        case busy, unavailable, invalidRecord, conflict, ineligible
    }

    enum Origin {
        case bootstrap(history: UpdateAssessment.History, launchID: UUID)
        case continuing(expected: UUID)

        func history(after prior: Checkpoint?) throws -> UpdateAssessment.History {
            switch self {
            case .bootstrap(let trusted, _):
                guard prior == nil else { throw Failure.conflict }
                return trusted
            case .continuing(let expected):
                guard let prior, prior.id == expected, let sequence = prior.sequence
                else { throw Failure.conflict }
                return .init(
                    installedSequence: sequence.installed,
                    highWater: sequence.highWater,
                    lastObserved: prior.transaction.lastObservation
                )
            }
        }
    }

    struct SequenceState: Codable, Equatable {
        var installed: UInt64
        let highWater: UInt64
        let issuedAt: Int64
        let expiresAt: Int64

        func authorizesForwardProgress(at time: Date) -> Bool {
            guard let seconds = Int64(exactly: time.timeIntervalSince1970.rounded(.down))
            else { return false }
            return issuedAt <= seconds && seconds < expiresAt
        }
    }

    struct Checkpoint: Codable, Identifiable {
        let sequence: SequenceState?
        let id: UUID
        let transaction: UpdateTransaction
        fileprivate let history: [UpdateTransaction.Transition]
        fileprivate(set) var confirmedLaunch: UUID?
        fileprivate(set) var launchIntent: Bool?

        fileprivate func replacing(_ transaction: UpdateTransaction) -> Checkpoint {
            Checkpoint(sequence: sequence, id: UUID(), transaction: transaction, history: history)
        }

        var completed: [UpdateTransaction.Transition] {
            switch transaction.step {
            case .updated(let change), .rolledBack(let change): return history + [change]
            default: return history
            }
        }
    }

    let directory: URL
    let key: SymmetricKey
    private let assessment: UpdateAssessment?
    private let limit: Int

    init(
        directory: URL,
        key: SymmetricKey,
        assessment: UpdateAssessment? = nil,
        maximumBytes: Int = 8 * 1024 * 1024
    ) {
        self.directory = directory
        self.key = key
        self.assessment = assessment
        self.limit = min(8 * 1024 * 1024, max(0, maximumBytes))
    }

    private var purpose: Data {
        guard let assessment else { return Data("recall-update-journal-v1".utf8) }
        return Data("recall-update-journal-v2".utf8)
            + assessment.publicKey.rawRepresentation + Data(assessment.channel.utf8)
    }

    private func locked<T>(
        _ body: (Checkpoint?, (Checkpoint, Int) throws -> Void) throws -> T
    ) throws -> T {
        let file = UpdateRecordFile<Checkpoint>(
            directory: directory,
            key: key,
            purpose: purpose,
            kind: .updates,
            limit: limit
        )
        return try file.withExclusiveAccess(
            validate: { prior in
                guard (prior.sequence != nil) == (assessment != nil) else {
                    throw Failure.invalidRecord
                }
            },
            body
        )
    }

    func current() throws -> Checkpoint? {
        try locked { prior, _ in prior }
    }

    func recheckStop(expected: UUID) throws -> Checkpoint {
        try locked { prior, save in
            guard let prior, prior.id == expected,
                prior.transaction.step == .stop
                    || (prior.transaction.step == .awaitingConfirmation
                        && prior.transaction.deferredForCallAt != nil),
                let sequence = prior.sequence
            else { throw Failure.conflict }
            guard sequence.authorizesForwardProgress(at: prior.transaction.lastObservation)
            else { throw Failure.ineligible }
            var transaction = prior.transaction
            transaction.requireStopConfirmation()
            let pending = prior.replacing(transaction)
            try save(pending, 64 * 1024)
            return pending
        }
    }

    func validateStop(
        expected: UUID,
        at time: Date,
        safety: UpdateTransaction.Safety,
        proof: UpdateCoordinator.StopProof? = nil
    ) throws -> Checkpoint {
        try locked { prior, save in
            guard let prior, prior.id == expected, prior.transaction.step == .awaitingConfirmation,
                let sequence = prior.sequence
            else { throw Failure.conflict }
            guard time >= prior.transaction.lastObservation,
                let seconds = Int64(exactly: time.timeIntervalSince1970.rounded(.down)),
                seconds >= sequence.expiresAt || sequence.authorizesForwardProgress(at: time)
            else { return prior }
            var transaction = prior.transaction
            if seconds >= sequence.expiresAt || safety == .safe {
                transaction.confirmStop(at: time)
            } else if safety == .call {
                transaction.deferForCall(at: time)
            } else {
                return prior
            }
            var validated = prior.replacing(transaction)
            if let proof, proof.launch == transaction.originalLaunch, safety == .safe,
                sequence.authorizesForwardProgress(at: time)
            {
                validated.confirmedLaunch = proof.launch
            }
            try save(validated, 64 * 1024)
            return validated
        }
    }

    func recordLaunchIntent(expected: UUID, at time: Date) throws -> Checkpoint {
        try locked { prior, save in
            guard let prior, prior.id == expected, let sequence = prior.sequence,
                prior.confirmedLaunch == prior.transaction.originalLaunch,
                prior.launchIntent == nil
            else { throw Failure.conflict }
            var tx = prior.transaction
            guard time.timeIntervalSince1970.isFinite, time >= tx.lastObservation,
                tx.step == .relaunch
                    || (tx.step == .launch && sequence.authorizesForwardProgress(at: time))
            else { throw Failure.ineligible }
            tx.recordLaunchIntent(at: time)
            var intent = prior.replacing(tx)
            intent.confirmedLaunch = prior.confirmedLaunch
            intent.launchIntent = true
            try save(intent, 0)
            return intent
        }
    }

    func begin(
        check: UpdateCheck,
        trigger: UpdateCheck.Trigger,
        segment: UpdateTransaction.Segment,
        observation: UpdateTransaction.Observation
    ) throws -> Checkpoint {
        guard assessment == nil else { throw Failure.ineligible }
        return try start(trigger: trigger, segment: segment, observation: observation) { _ in
            (check, nil)
        }
    }

    func reserve(
        from origin: Origin,
        installed: URL,
        candidate: URL,
        review: UpdateAssessment.SignedReview,
        trigger: UpdateCheck.Trigger,
        benchmark: UpdateCheck.Benchmark,
        paused: Bool,
        segment: UpdateTransaction.Segment,
        observation: UpdateTransaction.Observation,
        awaitingConfirmation: Bool = false,
        confirm: () throws -> Void = {}
    ) throws -> Checkpoint {
        guard let assessment else { throw Failure.ineligible }
        return try start(
            trigger: trigger,
            segment: segment,
            observation: observation,
            awaitingConfirmation: awaitingConfirmation
        ) { prior in
            let history = try origin.history(after: prior)
            if case .bootstrap(_, let launchID) = origin {
                guard case .running(_, let observed) = observation.runtime, observed == launchID
                else { throw Failure.conflict }
            }
            let report = try assessment.assess(
                installed: installed,
                candidate: candidate,
                review: review,
                history: history,
                trigger: trigger,
                benchmark: benchmark,
                now: observation.time,
                schema: observation.schema,
                paused: paused,
                safety: observation.safety
            )
            guard case .eligible(let sequence) = report.decision else { throw Failure.ineligible }
            let check = UpdateCheck(
                installed: report.installed,
                candidate: report.candidate,
                approval: .init(installed: report.installed, candidate: report.candidate),
                benchmark: benchmark
            )
            let reservation = SequenceState(
                installed: history.installedSequence,
                highWater: sequence,
                issuedAt: review.payload.issuedAt,
                expiresAt: review.payload.expiresAt
            )
            try confirm()
            return (check, reservation)
        }
    }

    private func start(
        trigger: UpdateCheck.Trigger,
        segment: UpdateTransaction.Segment,
        observation: UpdateTransaction.Observation,
        awaitingConfirmation: Bool = false,
        authorize: (Checkpoint?) throws -> (UpdateCheck, SequenceState?)
    ) throws -> Checkpoint {
        try locked { prior, save in
            if let prior {
                switch prior.transaction.step {
                case .updated(let change), .rolledBack(let change):
                    guard change.next == segment,
                        observation.time >= prior.transaction.lastObservation,
                        case .running(_, let id) = observation.runtime,
                        id == prior.transaction.activeLaunch
                    else { throw Failure.conflict }
                default: throw Failure.conflict
                }
            }
            let (check, sequence) = try authorize(prior)
            guard
                let transaction = UpdateTransaction(
                    check: check,
                    trigger: trigger,
                    segment: segment,
                    observation: observation,
                    awaitingConfirmation: awaitingConfirmation
                )
            else { throw Failure.ineligible }
            let checkpoint = Checkpoint(
                sequence: sequence,
                id: UUID(),
                transaction: transaction,
                history: prior?.completed ?? []
            )
            try save(checkpoint, 64 * 1024)
            return checkpoint
        }
    }

    func reconcile(
        expected: UUID,
        check: UpdateCheck,
        observation: UpdateTransaction.Observation,
        paused: Bool? = nil,
        stoppedAtLastCapture: Date? = nil,
        health: UpdateTransaction.Health? = nil,
        launchFailure: UpdateTransaction.LaunchFailure? = nil,
        rollbackSafe: Bool = false
    ) throws -> Checkpoint {
        try locked { prior, save in
            guard let prior, prior.id == expected else { throw Failure.conflict }
            var transaction = prior.transaction
            switch transaction.step {
            case .updated, .rolledBack, .needsAttention: return prior
            default: break
            }
            guard launchFailure == nil || prior.sequence != nil,
                paused == false || (paused == nil && assessment == nil),
                check.installed == transaction.previous.build,
                check.candidate == transaction.candidate,
                check.decision(at: observation.time, trigger: .manual) == .eligible
            else { throw Failure.ineligible }
            if transaction.step == .stop, let sequence = prior.sequence,
                observation.time < transaction.lastObservation,
                !sequence.authorizesForwardProgress(at: transaction.lastObservation)
            {
                throw Failure.ineligible
            }
            transaction.advance(
                observation,
                stoppedAtLastCapture: stoppedAtLastCapture,
                health: health,
                launchFailure: launchFailure,
                rollbackSafe: rollbackSafe,
                forwardAuthorized: prior.sequence?.authorizesForwardProgress(at: observation.time)
                    ?? true
            )
            var sequence = prior.sequence
            if case .updated = transaction.step, let accepted = sequence?.highWater {
                sequence?.installed = accepted
            }
            let checkpoint = Checkpoint(
                sequence: sequence,
                id: UUID(),
                transaction: transaction,
                history: prior.history,
                confirmedLaunch: prior.confirmedLaunch
            )
            try save(checkpoint, 0)
            return checkpoint
        }
    }

    static func withExclusiveLock<T>(on fd: Int32, _ body: () throws -> T) throws -> T {
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        defer { _ = flock(fd, LOCK_UN) }
        return try body()
    }
}
