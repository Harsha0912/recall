import Darwin
import Foundation

struct UpdateSupervisor {
    private typealias Failure = UpdateJournal.Failure
    typealias Tx = UpdateTransaction

    enum Hold: Error { case uncertainStop }

    struct Readiness {
        let authorized: Bool
        let writesIdle: Bool
        let exclusionsReady: Bool
        let fallbackReady: Bool
    }

    let coordinator: UpdateCoordinator
    let activation: UpdateActivation
    let idle: () throws -> Bool
    let readiness: (UpdateActivation.Trigger, Tx.Step) throws -> Readiness
    let stop: (UUID) throws -> Void
    let stoppedSource: () throws -> (launch: UUID, lastCapture: Date)
    let launch: (UpdateBuild, UUID) throws -> Void
    let health: (UUID) throws -> Tx.Health

    private var installed: URL {
        coordinator.directory.appendingPathComponent("Current.app", isDirectory: true)
    }

    private func load() throws -> UpdateStage {
        try UpdateStage(
            in: coordinator.directory.appendingPathComponent("pending-update", isDirectory: true),
            assessment: coordinator.assessment
        )
    }

    func offer(from origin: UpdateJournal.Origin, segment: Tx.Segment) throws -> UpdateDelivery {
        let stage = try load()
        try UpdateProducer(assessment: coordinator.assessment, now: coordinator.now)
            .verify(stage.review.payload, installed: installed, candidate: stage.candidate)
        return try UpdateDelivery(
            activation: activation,
            coordinator: coordinator,
            from: origin,
            installed: installed,
            candidate: stage.candidate,
            review: stage.review,
            segment: segment,
            supervised: true,
            validateStage: stage.validate,
            idle: idle
        )
    }

    func cancelBeforeDispatch(expected: UUID) throws -> UpdateJournal.Checkpoint {
        let history = UpdateCadenceHistory(
            directory: coordinator.directory,
            key: coordinator.key,
            assessment: coordinator.assessment
        )
        let journal = UpdateJournal(
            directory: coordinator.directory,
            key: coordinator.key,
            assessment: coordinator.assessment
        )
        return try history.withExclusiveAccess { stored, _ in
            let build = try coordinator.assessment.identity.inspect(bundle: installed)
            let status = try coordinator.observe()
            let time = coordinator.now()
            guard let stored, time >= stored.lastObserved,
                case .running(let current, _) = status.runtime, current == build
            else { throw Failure.ineligible }
            return try journal.cancelBeforeDispatch(
                expected: expected,
                at: time,
                runtime: status.runtime
            )
        }
    }

    func advance(expected: UUID) throws -> UpdateJournal.Checkpoint {
        let stage = try load()
        let release = stage.review.payload
        let journal = UpdateJournal(
            directory: coordinator.directory,
            key: coordinator.key,
            assessment: coordinator.assessment
        )
        guard var checkpoint = try journal.current(), checkpoint.id == expected,
            let sequence = checkpoint.sequence, let request = sequence.activation,
            request.candidate == release.candidate.revision,
            activation.installed == release.installed.revision,
            checkpoint.transaction.previous.build == release.installed,
            checkpoint.transaction.candidate == release.candidate,
            sequence.installed == release.installedSequence,
            sequence.highWater == release.candidateSequence,
            sequence.issuedAt == release.issuedAt, sequence.expiresAt == release.expiresAt
        else { throw Failure.conflict }
        let tx = checkpoint.transaction
        func observe() throws -> UpdateCoordinator.Status {
            let state = try readiness(request.trigger, tx.step)
            guard state.authorized, state.writesIdle, state.exclusionsReady, state.fallbackReady
            else { throw Failure.ineligible }
            let status = try coordinator.observe()
            guard status.benchmark == sequence.benchmark else { throw Failure.ineligible }
            return status
        }
        let guarded = UpdateCoordinator(
            directory: coordinator.directory,
            key: coordinator.key,
            assessment: coordinator.assessment,
            now: coordinator.now,
            observe: observe
        )
        if (tx.step == .stop || tx.step == .awaitingConfirmation)
            && checkpoint.stopIntent != true
        {
            _ = try coordinator.verifyBeforeStop(
                expected: expected,
                installed: installed,
                candidate: stage.candidate,
                stage: stage
            ) { confirmed in
                if request.trigger == .daily, try !idle() { throw Failure.ineligible }
                let status = try observe()
                try stage.validate()
                let now = coordinator.now()
                guard !status.paused, status.safety == .safe,
                    status.schema == release.installed.schema,
                    status.runtime
                        == .running(build: release.installed, launchID: tx.originalLaunch),
                    now >= confirmed.transaction.lastObservation,
                    sequence.authorizesForwardProgress(at: now)
                else { throw Failure.ineligible }
                try activation.validate(request, at: now)
                checkpoint = try journal.recordStopIntent(expected: confirmed.id, at: now)
                try stop(tx.originalLaunch)
            }
        }
        let source: (launch: UUID, lastCapture: Date)?
        if checkpoint.transaction.step == .stop {
            guard checkpoint.stopIntent == true, try observe().runtime == .stopped else {
                throw Hold.uncertainStop
            }
            source = try stoppedSource()
        } else {
            source = nil
        }
        let host = UpdateHost(
            coordinator: guarded,
            installed: installed,
            candidate: stage.candidate,
            exchange: {
                guard renamex_np(installed.path, stage.candidate.path, UInt32(RENAME_SWAP)) == 0
                else { throw Failure.unavailable }
            },
            launch: launch,
            stopForRollback: stop,
            health: health,
            rollbackSafe: {
                $0 == release.installed && release.installed.schema == release.candidate.schema
            }
        )
        return try host.advance(
            expected: checkpoint.id,
            lastCapture: source?.lastCapture,
            stoppedLaunch: source?.launch,
            stage: stage
        )
    }
}
