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

    func prepare(
        _ trigger: UpdateCadence.Trigger,
        from origin: UpdateJournal.Origin,
        installed: URL,
        candidate: URL,
        review: UpdateAssessment.SignedReview?,
        segment: UpdateTransaction.Segment
    ) throws -> Result {
        let history = UpdateCadenceHistory(directory: directory, key: key, assessment: assessment)
        let journal = UpdateJournal(directory: directory, key: key, assessment: assessment)
        return try history.withExclusiveAccess { stored, save in
            guard let stored else { throw UpdateCadence.Failure.discontinuity }
            let prior = try journal.current()
            if let prior {
                switch prior.transaction.step {
                case .updated, .rolledBack: break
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
                    awaitingConfirmation: true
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
                    eligible: false
                )
                return .pending(pending.id)
            }
            let status = try observe()
            let completion = now()
            let validated = try journal.validateStop(
                expected: stop.id,
                at: completion,
                eligible: status == initial && completion >= lastObserved
            )
            guard validated.transaction.step == .stop,
                validated.sequence?.authorizesForwardProgress(at: completion) == true
            else { return .pending(validated.id) }
            return .reserved(validated.id, outcome)
        }
    }
}
