import CryptoKit
import Darwin
import Foundation

struct UpdateJournal {
    enum Failure: Error {
        case busy, unavailable, invalidRecord, conflict, ineligible
    }

    struct Checkpoint: Codable {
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
    private let limit: Int

    init(directory: URL, key: SymmetricKey, maximumBytes: Int = 8 * 1024 * 1024) {
        self.directory = directory
        self.key = key
        self.limit = min(8 * 1024 * 1024, max(0, maximumBytes))
    }

    private static let purpose = Data("recall-update-journal-v1".utf8)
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
            guard check.installed == transaction.previous.build,
                check.candidate == transaction.candidate,
                check.decision(at: observation.time, trigger: .manual) == .eligible
            else { throw Failure.ineligible }
            transaction.advance(
                observation,
                stoppedAtLastCapture: stoppedAtLastCapture,
                health: health,
                rollbackSafe: rollbackSafe
            )
            return try save(
                transaction,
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
            let plaintext = try? AES.GCM.open(box, using: key, authenticating: Self.purpose),
            let checkpoint = try? JSONDecoder().decode(Checkpoint.self, from: plaintext)
        else { throw Failure.invalidRecord }
        return checkpoint
    }

    private static let transitionReserve = 64 * 1024

    private func save(
        _ transaction: UpdateTransaction,
        history: [UpdateTransaction.Transition],
        folder: Int32,
        expected: UUID?
    ) throws -> Checkpoint {
        let checkpoint = Checkpoint(id: UUID(), transaction: transaction, history: history)
        let data = try JSONEncoder().encode(checkpoint)
        let box = try AES.GCM.seal(data, using: key, authenticating: Self.purpose)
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
