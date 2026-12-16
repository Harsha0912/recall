import CryptoKit
import Darwin
import Foundation

package struct UpdateAutomationReport: Codable, Equatable, Sendable {
    package enum Phase: String, Codable, Sendable {
        case idle, unverified, offered, waiting, switching, updated, rolledBack, cancelled
        case attention
    }

    package enum Wait: String, Codable, Sendable {
        case call, paused, unsafeCapture, uncertain, busy, notIdle, notAuthorized, ineligible
    }

    package enum Blocker: String, Codable, Sendable {
        case workspace, enrollment, activationSession, recorderControl, launchIdentity, healthProbe
    }

    package struct Recovery: Codable, Equatable, Sendable {
        package let restored: Bool
        package let captureGapSeconds: Double
    }

    package static let fileName = "update-status.json"

    package let phase: Phase
    package var wait: Wait?
    package var running: String?
    package var installed: String?
    package var verified: String?
    package var sequence: UInt64?
    package var recovery: Recovery?
    package var checkedAt: Date?
    package var blockers: [Blocker]?

    package static func read(in directory: URL) throws -> UpdateAutomationReport {
        let data = try Data(contentsOf: directory.appendingPathComponent(fileName))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    func publish(in directory: URL) throws {
        let target = directory.appendingPathComponent(Self.fileName)
        let scratch = directory.appendingPathComponent(".\(Self.fileName)-\(UUID().uuidString)")
        let fd = open(scratch.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw UpdateJournal.Failure.unavailable }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var moved = false
        defer { if !moved { unlink(scratch.path) } }
        try output.write(contentsOf: encoded())
        try output.close()
        guard rename(scratch.path, target.path) == 0 else {
            throw UpdateJournal.Failure.unavailable
        }
        moved = true
    }
}

final class UpdateAutomation {
    typealias Report = UpdateAutomationReport
    static let productionGaps: [Report.Blocker] = [
        .activationSession, .recorderControl, .launchIdentity, .healthProbe,
    ]
    private typealias Failure = UpdateJournal.Failure

    struct Host {
        let now: () -> Date
        let observe: () throws -> UpdateCoordinator.Status
        let segmentStart: () throws -> Date
        let idle: () throws -> Bool
        let readiness:
            (UpdateActivation.Trigger, UpdateTransaction.Step) throws -> UpdateSupervisor.Readiness
        let recorder: UpdateRecorder
    }

    let directory: URL
    let key: SymmetricKey
    let assessment: UpdateAssessment
    let activation: UpdateActivation
    let host: Host
    var stepLimit = 12
    var tickLimit: TimeInterval = 600
    private var delivery: UpdateDelivery?

    init(
        directory: URL,
        key: SymmetricKey,
        assessment: UpdateAssessment,
        activation: UpdateActivation,
        host: Host
    ) {
        self.directory = directory
        self.key = key
        self.assessment = assessment
        self.activation = activation
        self.host = host
    }

    private var coordinator: UpdateCoordinator {
        UpdateCoordinator(
            directory: directory,
            key: key,
            assessment: assessment,
            now: host.now,
            observe: host.observe
        )
    }

    private var journal: UpdateJournal {
        UpdateJournal(directory: directory, key: key, assessment: assessment)
    }

    private func readiness(
        _ trigger: UpdateActivation.Trigger,
        _ step: UpdateTransaction.Step
    ) throws -> UpdateSupervisor.Readiness {
        let state = try host.readiness(trigger, step)
        return .init(
            authorized: state.authorized && host.recorder.controllable,
            writesIdle: state.writesIdle,
            exclusionsReady: state.exclusionsReady,
            fallbackReady: state.fallbackReady
        )
    }

    private var supervisor: UpdateSupervisor {
        let recorder = host.recorder
        return UpdateSupervisor(
            coordinator: coordinator,
            activation: activation,
            idle: host.idle,
            readiness: readiness,
            stop: recorder.stop,
            stoppedSource: recorder.stoppedSource,
            launch: recorder.launch,
            health: recorder.health
        )
    }

    private func stage() throws -> UpdateStage? {
        try UpdateStage.loadIfPresent(
            in: directory.appendingPathComponent("pending-update", isDirectory: true),
            assessment: assessment
        )
    }

    func tick() -> Report {
        do {
            return try UpdateWorkerLock.hold(in: directory) {
                let report = summary(attempt())
                try? report.publish(in: directory)
                return report
            }
        } catch {
            return summary(failure(error))
        }
    }

    private func attempt() -> Report {
        do {
            return try advance()
        } catch {
            return failure(error)
        }
    }

    private func failure(_ error: any Error) -> Report {
        switch error {
        case Failure.busy, UpdateCadence.Failure.busy:
            return Report(phase: .waiting, wait: .busy)
        case is UpdateIdentity.Failure:
            delivery = nil
            return Report(phase: .unverified)
        case Failure.ineligible:
            return Report(phase: .waiting, wait: .ineligible)
        default:
            return Report(phase: .attention)
        }
    }

    private func summary(_ base: Report) -> Report {
        var report = base
        if case .running(let build, _) = try? host.observe().runtime {
            report.running = String(build.revision.prefix(12))
        }
        if report.phase != .unverified, let pending = try? stage() {
            report.verified = String(pending.review.payload.candidate.revision.prefix(12))
            report.sequence = pending.review.payload.candidateSequence
        }
        let time = host.now().timeIntervalSince1970.rounded(.down)
        report.checkedAt = time.isFinite ? Date(timeIntervalSince1970: time) : nil
        return report
    }

    private func advance() throws -> Report {
        let current = try journal.current()
        if let current, current.transaction.continuation == nil {
            return try drive(current)
        }
        guard let pending = try stage() else {
            delivery = nil
            return Report(phase: .idle)
        }
        if let current, let sequence = current.sequence,
            pending.review.payload.candidateSequence <= sequence.highWater
        {
            delivery = nil
            return finished(current)
        }
        if let delivery {
            if let result = try delivery.prepareRequested() {
                self.delivery = nil
                switch result {
                case .reserved(let id, _), .pending(let id):
                    guard let reserved = try journal.current(), reserved.id == id else {
                        throw Failure.conflict
                    }
                    return try drive(reserved)
                case .checked:
                    return try waiting(nil)
                }
            }
            if try activation.current(at: host.now())?.id == delivery.offer.id {
                return Report(phase: .offered)
            }
            self.delivery = nil
        }
        let origin: UpdateJournal.Origin
        let segment: UpdateTransaction.Segment
        if let current, let continuation = current.transaction.continuation {
            origin = .continuing(expected: current.id)
            segment = continuation
        } else {
            guard case .running(let build, let launch) = try host.observe().runtime else {
                throw Failure.ineligible
            }
            let history = UpdateCadenceHistory(
                directory: directory,
                key: key,
                assessment: assessment
            )
            let observed = try history.withExclusiveAccess { stored, _ in stored?.lastObserved }
            guard let observed else { throw UpdateCadence.Failure.discontinuity }
            let installed = pending.review.payload.installedSequence
            origin = .bootstrap(
                history: .init(
                    installedSequence: installed,
                    highWater: installed,
                    lastObserved: observed
                ),
                launchID: launch
            )
            segment = .init(build: build, start: try host.segmentStart())
        }
        delivery = try supervisor.offer(from: origin, segment: segment)
        return Report(phase: .offered)
    }

    private func drive(_ start: UpdateJournal.Checkpoint) throws -> Report {
        var checkpoint = start
        let began = host.now()
        for _ in 0..<stepLimit {
            switch checkpoint.transaction.step {
            case .updated, .rolledBack, .cancelled: return finished(checkpoint)
            case .needsAttention: return Report(phase: .attention)
            default: break
            }
            do {
                checkpoint = try supervisor.advance(expected: checkpoint.id)
            } catch UpdateSupervisor.Hold.uncertainStop {
                return Report(phase: .attention)
            } catch Failure.ineligible {
                guard let latest = try journal.current() else { throw Failure.conflict }
                if try expiredBeforeDispatch(latest) {
                    return finished(try supervisor.cancelBeforeDispatch(expected: latest.id))
                }
                return try waiting(latest)
            }
            let elapsed = host.now().timeIntervalSince(began)
            guard elapsed.isFinite, elapsed < tickLimit else { break }
        }
        switch checkpoint.transaction.step {
        case .updated, .rolledBack, .cancelled: return finished(checkpoint)
        case .needsAttention: return Report(phase: .attention)
        default: return Report(phase: .switching)
        }
    }

    private func expiredBeforeDispatch(_ checkpoint: UpdateJournal.Checkpoint) throws -> Bool {
        let step = checkpoint.transaction.step
        guard step == .awaitingConfirmation || step == .stop, checkpoint.stopIntent != true,
            let receipt = checkpoint.sequence?.activation
        else { return false }
        do {
            try activation.validate(receipt, at: host.now())
            return false
        } catch Failure.ineligible {
            return true
        }
    }

    private func waiting(_ checkpoint: UpdateJournal.Checkpoint?) throws -> Report {
        let status = try host.observe()
        func wait(_ reason: Report.Wait) -> Report { Report(phase: .waiting, wait: reason) }
        if status.safety == .call { return wait(.call) }
        if status.paused { return wait(.paused) }
        if status.safety == .unsafeCapture { return wait(.unsafeCapture) }
        if status.safety == .uncertain { return wait(.uncertain) }
        if let checkpoint, let trigger = checkpoint.sequence?.activation?.trigger {
            let state = try readiness(trigger, checkpoint.transaction.step)
            if !state.writesIdle || !state.exclusionsReady || !state.fallbackReady {
                return wait(.busy)
            }
            if !state.authorized { return wait(.notAuthorized) }
            if trigger == .daily, try !host.idle() { return wait(.notIdle) }
        }
        return wait(.ineligible)
    }

    private func finished(_ checkpoint: UpdateJournal.Checkpoint) -> Report {
        let phase: Report.Phase
        switch checkpoint.transaction.step {
        case .updated: phase = .updated
        case .rolledBack: phase = .rolledBack
        case .cancelled: phase = .cancelled
        case .needsAttention: phase = .attention
        default: phase = .switching
        }
        var report = Report(phase: phase)
        if phase != .cancelled, let transition = checkpoint.completed.last {
            report.recovery = .init(
                restored: phase == .rolledBack,
                captureGapSeconds: transition.captureGap
            )
        }
        return report
    }
}

enum UpdateWorkerLock {
    static func hold<T>(
        in directory: URL,
        name: String = "update-worker.lock",
        _ body: () throws -> T
    ) throws -> T {
        guard directory.isFileURL, !directory.path.utf8.contains(0) else {
            throw UpdateJournal.Failure.unavailable
        }
        let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { throw UpdateJournal.Failure.unavailable }
        defer { close(root) }
        let fd = openat(
            root,
            name,
            O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC,
            0o600
        )
        guard fd >= 0 else { throw UpdateJournal.Failure.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
            info.st_nlink == 1, info.st_mode & 0o077 == 0
        else { throw UpdateJournal.Failure.unavailable }
        return try UpdateJournal.withExclusiveLock(on: fd, body)
    }
}
