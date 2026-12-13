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

    struct Checkpoint: Codable {
        let sequence: SequenceState?
        let id: UUID
        let transaction: UpdateTransaction
        fileprivate let history: [UpdateTransaction.Transition]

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

    private static let name = "updates.sealed"

    func current() throws -> Checkpoint? {
        try locked { try read($0) }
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
        observation: UpdateTransaction.Observation
    ) throws -> Checkpoint {
        guard let assessment else { throw Failure.ineligible }
        return try start(trigger: trigger, segment: segment, observation: observation) { prior in
            let history: UpdateAssessment.History
            switch origin {
            case .bootstrap(let trusted, let launchID):
                guard prior == nil, case .running(_, let observed) = observation.runtime,
                    observed == launchID
                else { throw Failure.conflict }
                history = trusted
            case .continuing(let expected):
                guard let prior, prior.id == expected, let sequence = prior.sequence
                else { throw Failure.conflict }
                history = .init(
                    installedSequence: sequence.installed,
                    highWater: sequence.highWater,
                    lastObserved: prior.transaction.lastObservation
                )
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
            return (check, reservation)
        }
    }

    private func start(
        trigger: UpdateCheck.Trigger,
        segment: UpdateTransaction.Segment,
        observation: UpdateTransaction.Observation,
        authorize: (Checkpoint?) throws -> (UpdateCheck, SequenceState?)
    ) throws -> Checkpoint {
        try locked { folder in
            let prior = try read(folder)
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
                    observation: observation
                )
            else { throw Failure.ineligible }
            return try save(
                transaction,
                sequence: sequence,
                history: prior?.completed ?? [],
                folder: folder,
                expected: prior?.id
            )
        }
    }

    func reconcile(
        expected: UUID,
        check: UpdateCheck,
        observation: UpdateTransaction.Observation,
        paused: Bool? = nil,
        stoppedAtLastCapture: Date? = nil,
        health: UpdateTransaction.Health? = nil,
        rollbackSafe: Bool = false
    ) throws -> Checkpoint {
        try locked { folder in
            guard let prior = try read(folder), prior.id == expected else { throw Failure.conflict }
            var transaction = prior.transaction
            switch transaction.step {
            case .updated, .rolledBack, .needsAttention: return prior
            default: break
            }
            guard paused == false || (paused == nil && assessment == nil),
                check.installed == transaction.previous.build,
                check.candidate == transaction.candidate,
                check.decision(at: observation.time, trigger: .manual) == .eligible
            else { throw Failure.ineligible }
            transaction.advance(
                observation,
                stoppedAtLastCapture: stoppedAtLastCapture,
                health: health,
                rollbackSafe: rollbackSafe,
                forwardAuthorized: prior.sequence?.authorizesForwardProgress(at: observation.time)
                    ?? true
            )
            var sequence = prior.sequence
            if case .updated = transaction.step, let accepted = sequence?.highWater {
                sequence?.installed = accepted
            }
            return try save(
                transaction,
                sequence: sequence,
                history: prior.history,
                folder: folder,
                expected: expected
            )
        }
    }

    private func locked<T>(_ body: (Int32) throws -> T) throws -> T {
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw Failure.unavailable }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { throw Failure.unavailable }
        let fd = openat(folder, "updates.lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        return try Self.withExclusiveLock(on: fd) { try body(folder) }
    }

    static func withExclusiveLock<T>(on fd: Int32, _ body: () throws -> T) throws -> T {
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        defer { _ = flock(fd, LOCK_UN) }
        return try body()
    }

    private func read(_ folder: Int32) throws -> Checkpoint? {
        let fd = openat(folder, Self.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Failure.unavailable
        }
        let input = FileHandle(fileDescriptor: fd)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_nlink == 1, info.st_uid == geteuid(), info.st_size > 0,
            info.st_size <= limit,
            let data = try input.read(upToCount: limit), data.count == info.st_size,
            let box = try? AES.GCM.SealedBox(combined: data),
            let plaintext = try? AES.GCM.open(box, using: key, authenticating: purpose),
            let checkpoint = try? JSONDecoder().decode(Checkpoint.self, from: plaintext),
            (checkpoint.sequence != nil) == (assessment != nil)
        else { throw Failure.invalidRecord }
        return checkpoint
    }

    private static let transitionReserve = 64 * 1024

    private func save(
        _ transaction: UpdateTransaction,
        sequence: SequenceState?,
        history: [UpdateTransaction.Transition],
        folder: Int32,
        expected: UUID?
    ) throws -> Checkpoint {
        let checkpoint = Checkpoint(
            sequence: sequence,
            id: UUID(),
            transaction: transaction,
            history: history
        )
        let data = try JSONEncoder().encode(checkpoint)
        let box = try AES.GCM.seal(data, using: key, authenticating: purpose)
        let reserve = transaction.step == .stop ? Self.transitionReserve : 0
        guard let sealed = box.combined, sealed.count <= limit - reserve else {
            throw Failure.unavailable
        }
        let temporary = ".updates-\(checkpoint.id)"
        let fd = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { unlinkat(folder, temporary, 0) }
        let output = FileHandle(fileDescriptor: fd)
        defer { try? output.close() }
        try output.write(contentsOf: sealed)
        try output.synchronize()
        guard try read(folder)?.id == expected else { throw Failure.conflict }
        let flags = expected == nil ? UInt32(RENAME_EXCL) : 0
        guard renameatx_np(folder, temporary, folder, Self.name, flags) == 0,
            fsync(folder) == 0
        else { throw Failure.unavailable }
        return checkpoint
    }
}
