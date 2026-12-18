import CryptoKit
import Foundation

struct UpdateCoordinator {
    struct Status: Equatable {
        let benchmark: UpdateCheck.Benchmark
        let paused: Bool
        let safety: UpdateTransaction.Safety
        let schema: Int?
        let runtime: UpdateTransaction.Runtime
    }

    enum Result {
        case pending(UUID)
        case checked(UpdateCadence.Outcome)
        case reserved(UUID, UpdateCadence.Outcome)
    }

    let directory: URL
    let key: SymmetricKey
    let assessment: UpdateAssessment
    let now: () -> Date
    let observe: () throws -> Status

    private var history: UpdateCadenceHistory {
        UpdateCadenceHistory(directory: directory, key: key, assessment: assessment)
    }

    private var journal: UpdateJournal {
        UpdateJournal(directory: directory, key: key, assessment: assessment)
    }

    struct StopProof {
        let launch: UUID

        fileprivate init(_ launch: UUID) {
            self.launch = launch
        }
    }

    struct ConfirmedStop {
        let id: UUID
        let check: UpdateCheck
    }

    private func verifiedStatus(
        _ transaction: UpdateTransaction,
        installed: URL,
        candidate: URL,
        stage: UpdateStage? = nil
    ) throws -> (Status, UpdateCheck) {
        let approval = UpdateCheck.Approval(
            installed: transaction.previous.build,
            candidate: transaction.candidate
        )
        var observed: Status?
        try assessment.identity.verifyUpgrade(
            installed: installed,
            candidate: candidate,
            approval: approval,
            review: stage.map { ($0.review.payload, assessment.publicKey.rawRepresentation) },
            requireEnrollment: stage != nil
        ) {
            observed = try observe()
        }
        guard let status = observed else { throw UpdateJournal.Failure.ineligible }
        let check = UpdateCheck(
            installed: approval.installed,
            candidate: approval.candidate,
            approval: approval,
            benchmark: status.benchmark
        )
        return (status, check)
    }

    func verifyBeforeStop(
        expected: UUID,
        installed: URL,
        candidate: URL,
        stage: UpdateStage? = nil,
        stop: ((UpdateJournal.Checkpoint) throws -> Void)? = nil
    ) throws -> ConfirmedStop {
        try history.withExclusiveAccess { stored, _ in
            guard let stored else { throw UpdateCadence.Failure.discontinuity }
            let pending = try journal.recheckStop(expected: expected)
            let (status, check) = try verifiedStatus(
                pending.transaction,
                installed: installed,
                candidate: candidate,
                stage: stage
            )
            let time = now()
            let unchanged =
                time >= stored.lastObserved
                && check.decision(at: time, trigger: .manual) == .eligible
                && !status.paused
                && status.schema == check.installed.schema
                && status.runtime
                    == .running(
                        build: check.installed,
                        launchID: pending.transaction.originalLaunch
                    )
            let validated = try journal.validateStop(
                expected: pending.id,
                at: time,
                safety: unchanged ? status.safety : .uncertain,
                proof: unchanged && status.safety == .safe
                    ? StopProof(pending.transaction.originalLaunch) : nil
            )
            guard unchanged, status.safety == .safe, validated.transaction.step == .stop,
                validated.confirmedLaunch == pending.transaction.originalLaunch,
                validated.sequence?.authorizesForwardProgress(at: time) == true
            else { throw UpdateJournal.Failure.ineligible }
            try stop?(validated)
            return ConfirmedStop(id: validated.id, check: check)
        }
    }

    func prepare(
        _ trigger: UpdateCadence.Trigger,
        from origin: UpdateJournal.Origin,
        installed: URL,
        candidate: URL,
        review: UpdateAssessment.SignedReview?,
        segment: UpdateTransaction.Segment,
        activation: UpdateActivation.Receipt? = nil
    ) throws -> Result {
        return try history.withExclusiveAccess { stored, save in
            guard let stored else { throw UpdateCadence.Failure.discontinuity }
            let prior = try journal.current()
            if let prior {
                switch prior.transaction.step {
                case .updated, .rolledBack, .cancelled: break
                default: return .pending(prior.id)
                }
            }
            let releases = try origin.history(after: prior)
            var initial: Status?
            var lastObserved = stored.lastObserved
            let cadence = UpdateCadence(
                assessment: assessment,
                history: history,
                now: {
                    lastObserved = now()
                    return lastObserved
                },
                evidence: {
                    let status = try observe()
                    initial = status
                    return .init(
                        installed: installed,
                        candidate: candidate,
                        review: review,
                        releases: releases,
                        benchmark: status.benchmark,
                        schema: status.schema,
                        paused: status.paused,
                        safety: status.safety
                    )
                }
            )
            var stop: UpdateJournal.Checkpoint?
            let outcome = try cadence.checkLocked(trigger, stored: stored, save: save) {
                report,
                schedule,
                time in
                guard let review, let initial, try observe() == initial
                else { throw UpdateJournal.Failure.ineligible }
                let observation = UpdateTransaction.Observation(
                    time: time,
                    safety: initial.safety,
                    verifiedInstalled: report.installed,
                    verifiedAlternate: report.candidate,
                    schema: initial.schema,
                    runtime: initial.runtime
                )
                var confirmed = time
                stop = try journal.reserve(
                    from: origin,
                    installed: installed,
                    candidate: candidate,
                    review: review,
                    trigger: schedule,
                    benchmark: initial.benchmark,
                    paused: initial.paused,
                    segment: segment,
                    observation: observation,
                    awaitingConfirmation: true,
                    activation: activation
                ) {
                    guard try observe() == initial else { throw UpdateJournal.Failure.ineligible }
                    confirmed = now()
                    guard confirmed >= time,
                        let seconds = Int64(
                            exactly: confirmed.timeIntervalSince1970.rounded(.down)
                        ),
                        seconds < review.payload.expiresAt
                    else { throw UpdateJournal.Failure.ineligible }
                }
                return confirmed
            }
            guard let stop else { return .checked(outcome) }
            guard let report = outcome.report, case .eligible = report.decision else {
                let pending = try journal.validateStop(
                    expected: stop.id,
                    at: lastObserved,
                    safety: .uncertain
                )
                return .pending(pending.id)
            }
            let (status, _) = try verifiedStatus(
                stop.transaction,
                installed: installed,
                candidate: candidate
            )
            let completion = now()
            let unchanged =
                status.benchmark == initial?.benchmark && !status.paused
                && status.schema == initial?.schema && status.runtime == initial?.runtime
                && completion >= lastObserved
            let validated = try journal.validateStop(
                expected: stop.id,
                at: completion,
                safety: unchanged ? status.safety : .uncertain
            )
            guard validated.transaction.step == .stop,
                validated.sequence?.authorizesForwardProgress(at: completion) == true
            else { return .pending(validated.id) }
            return .reserved(validated.id, outcome)
        }
    }
}
