import Foundation

struct UpdateHost {
    private typealias Failure = UpdateJournal.Failure
    private typealias Tx = UpdateTransaction

    let coordinator: UpdateCoordinator
    let installed: URL
    let candidate: URL
    let exchange: () throws -> Void
    let launch: (UpdateBuild, UUID) throws -> Void
    let stopForRollback: (UUID) throws -> Void
    let health: (UUID) throws -> UpdateTransaction.Health
    let rollbackSafe: (UpdateBuild) throws -> Bool

    private struct Snapshot {
        let check: UpdateCheck
        let observation: Tx.Observation
        let swapped: Bool
        let recoverable: Bool
    }

    func advance(
        expected: UUID,
        lastCapture: Date? = nil,
        stoppedLaunch: UUID? = nil,
        stage: UpdateStage? = nil
    ) throws
        -> UpdateJournal.Checkpoint
    {
        let assessment = coordinator.assessment
        let history = UpdateCadenceHistory(
            directory: coordinator.directory,
            key: coordinator.key,
            assessment: assessment
        )
        let journal = UpdateJournal(
            directory: coordinator.directory,
            key: coordinator.key,
            assessment: assessment
        )
        return try history.withExclusiveAccess { stored, save in
            guard var cadence = stored else { throw UpdateCadence.Failure.discontinuity }
            guard let prior = try journal.current(), prior.id == expected,
                let sequence = prior.sequence
            else { throw Failure.conflict }
            let tx = prior.transaction
            switch tx.step {
            case .awaitingConfirmation, .updated, .rolledBack, .cancelled, .needsAttention:
                throw Failure.conflict
            default: break
            }
            guard prior.confirmedLaunch == tx.originalLaunch else { throw Failure.ineligible }
            if tx.step == .stop {
                guard stoppedLaunch == tx.originalLaunch, lastCapture != nil else {
                    throw Failure.ineligible
                }
            } else if stoppedLaunch != nil || lastCapture != nil {
                throw Failure.ineligible
            }
            var checkpoint = prior
            let original = tx.previous.build
            let approval = UpdateCheck.Approval(installed: original, candidate: tx.candidate)

            func snapshot() throws -> Snapshot {
                let swapped = try assessment.identity.inspect(bundle: installed) == tx.candidate
                let recoverable = try rollbackSafe(original)
                var status: UpdateCoordinator.Status?
                try assessment.identity.verifyUpgrade(
                    installed: swapped ? candidate : installed,
                    candidate: swapped ? installed : candidate,
                    approval: approval,
                    review: stage.map {
                        ($0.review.payload, assessment.publicKey.rawRepresentation)
                    },
                    requireEnrollment: stage != nil
                ) {
                    status = try coordinator.observe()
                }
                guard let status else { throw Failure.ineligible }
                let check = UpdateCheck(
                    installed: original,
                    candidate: tx.candidate,
                    approval: approval,
                    benchmark: status.benchmark
                )
                if let stage {
                    guard try coordinator.observe() == status else { throw Failure.ineligible }
                    try stage.validate()
                }
                let time = coordinator.now()
                guard time >= cadence.lastObserved, time >= tx.lastObservation,
                    Int64(exactly: time.timeIntervalSince1970.rounded(.down)) != nil
                else { throw Failure.ineligible }
                if time > cadence.lastObserved {
                    cadence.lastObserved = time
                    try save(cadence)
                }
                guard !status.paused, status.safety == .safe, status.schema == original.schema,
                    status.runtime != .unknown || checkpoint.launchIntent == true,
                    check.decision(at: time, trigger: .manual) == .eligible
                else { throw Failure.ineligible }
                guard try journal.current()?.id == checkpoint.id else { throw Failure.conflict }
                let observation = Tx.Observation(
                    time: time,
                    safety: status.safety,
                    verifiedInstalled: swapped ? tx.candidate : original,
                    verifiedAlternate: swapped ? original : tx.candidate,
                    schema: status.schema,
                    runtime: status.runtime
                )
                return Snapshot(
                    check: check,
                    observation: observation,
                    swapped: swapped,
                    recoverable: recoverable
                )
            }

            let before = try snapshot()
            let forward = sequence.authorizesForwardProgress(at: before.observation.time)
            let runtime = before.observation.runtime
            var evidence: Tx.Health?
            var launchFailure: Tx.LaunchFailure?
            var after = before
            switch tx.step {
            case .stop:
                guard runtime == .stopped, !before.swapped, let lastCapture,
                    lastCapture >= tx.previous.start, lastCapture <= before.observation.time
                else { throw Failure.ineligible }
            case .exchange, .restore:
                guard runtime == .stopped else { throw Failure.ineligible }
                let upgrading = tx.step == .exchange
                if before.swapped != upgrading && (!upgrading || forward) {
                    guard before.recoverable else { throw Failure.ineligible }
                    try exchange()
                    after = try snapshot()
                }
            case .launch, .relaunch:
                let upgrading = tx.step == .launch
                guard before.swapped == upgrading else { throw Failure.ineligible }
                if prior.launchIntent == true { break }
                guard runtime == .stopped else { throw Failure.ineligible }
                if upgrading && !forward { break }
                guard before.recoverable else { throw Failure.ineligible }
                checkpoint = try journal.recordLaunchIntent(
                    expected: expected,
                    at: before.observation.time
                )
                after = try snapshot()
                guard after.observation.runtime == .stopped, after.swapped == upgrading,
                    after.recoverable
                else { throw Failure.ineligible }
                if upgrading && !sequence.authorizesForwardProgress(at: after.observation.time) {
                    launchFailure = .notStarted
                    break
                }
                do {
                    try launch(upgrading ? tx.candidate : original, checkpoint.id)
                } catch Tx.LaunchFailure.notStarted {
                    after = try snapshot()
                    guard after.observation.runtime == .stopped, after.swapped == upgrading,
                        after.recoverable
                    else { throw Failure.ineligible }
                    launchFailure = .notStarted
                    break
                } catch {
                    after = try snapshot()
                    guard after.observation.runtime == .stopped else { throw error }
                    break
                }
                after = try snapshot()
            case .verify, .verifyRecovery, .stopForRollback:
                guard before.swapped == (tx.step != .verifyRecovery) else {
                    throw Failure.ineligible
                }
                if case .running(let build, let id) = runtime {
                    guard id == tx.activeLaunch, build == before.observation.verifiedInstalled
                    else { throw Failure.ineligible }
                    if tx.step == .stopForRollback {
                        guard before.recoverable else { throw Failure.ineligible }
                        if sequence.activation != nil {
                            guard prior.stopIntent != true else {
                                throw UpdateSupervisor.Hold.uncertainStop
                            }
                            checkpoint = try journal.recordStopIntent(
                                expected: expected,
                                at: before.observation.time
                            )
                        }
                        try stopForRollback(id)
                    } else if tx.step == .verifyRecovery || forward {
                        evidence = try health(id)
                    }
                    after = try snapshot()
                }
            default: throw Failure.conflict
            }
            if checkpoint.launchIntent == true,
                case .running(_, let reported) = after.observation.runtime,
                reported != checkpoint.id
            {
                throw Failure.conflict
            }
            let ambiguous =
                checkpoint.launchIntent == true && launchFailure == nil
                && after.observation.runtime == .stopped
            return try journal.reconcile(
                expected: checkpoint.id,
                check: after.check,
                observation: after.observation,
                paused: false,
                stoppedAtLastCapture: lastCapture,
                health: evidence,
                launchFailure: launchFailure,
                rollbackSafe: after.recoverable && !ambiguous
            )
        }
    }
}
