import CryptoKit
import Darwin
import Foundation

struct UpdateRecordFile<Record: Codable & Identifiable> where Record.ID == UUID {
    enum Kind: String { case updates, cadence, activation }
    private typealias Failure = UpdateJournal.Failure
    let directory: URL
    let key: SymmetricKey
    let purpose: Data
    let kind: Kind
    let limit: Int
    private var noLinks: Int32 { kind == .updates ? O_NOFOLLOW : O_NOFOLLOW_ANY }
    private var name: String { kind.rawValue + ".sealed" }
    private var lockName: String { kind.rawValue + ".lock" }

    private func privateFile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1
            && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    private func matches(_ fd: Int32, _ folder: Int32, _ path: String) -> Bool {
        var file = stat()
        var entry = stat()
        return fstat(fd, &file) == 0 && privateFile(file)
            && fstatat(folder, path, &entry, AT_SYMLINK_NOFOLLOW) == 0
            && file.st_dev == entry.st_dev && file.st_ino == entry.st_ino
    }

    private func matchesDirectory(_ fd: Int32) -> Bool {
        let current = open(directory.path, O_RDONLY | O_DIRECTORY | noLinks | O_CLOEXEC)
        guard current >= 0 else { return false }
        defer { close(current) }
        var original = stat()
        var entry = stat()
        return fstat(fd, &original) == 0 && fstat(current, &entry) == 0
            && entry.st_uid == geteuid() && entry.st_mode & 0o077 == 0
            && original.st_dev == entry.st_dev && original.st_ino == entry.st_ino
    }

    func withExclusiveAccess<T>(
        validate: (Record) throws -> Void = { _ in },
        _ body: (Record?, (Record, Int) throws -> Void) throws -> T
    ) throws -> T {
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | noLinks | O_CLOEXEC)
        guard folder >= 0 else { throw Failure.unavailable }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { throw Failure.unavailable }
        let fd = openat(
            folder,
            lockName,
            O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC,
            0o600
        )
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        guard matches(fd, folder, lockName) else { throw Failure.unavailable }
        return try UpdateJournal.withExclusiveLock(on: fd) {
            var current = try read(folder)
            if let current { try validate(current) }
            return try body(current) { next, reserve in
                try save(next, reserve: reserve, folder: folder, lock: fd, expected: current?.id)
                current = next
            }
        }
    }

    private func read(_ folder: Int32) throws -> Record? {
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Failure.unavailable
        }
        let input = FileHandle(fileDescriptor: fd)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, privateFile(info), info.st_size > 0,
            info.st_size <= limit,
            let data = try input.read(upToCount: limit), data.count == info.st_size,
            let box = try? AES.GCM.SealedBox(combined: data),
            let plaintext = try? AES.GCM.open(box, using: key, authenticating: purpose),
            let checkpoint = try? JSONDecoder().decode(Record.self, from: plaintext)
        else { throw Failure.invalidRecord }
        return checkpoint
    }

    private func save(
        _ checkpoint: Record,
        reserve: Int,
        folder: Int32,
        lock: Int32,
        expected: UUID?
    ) throws {
        let data = try JSONEncoder().encode(checkpoint)
        let box = try AES.GCM.seal(data, using: key, authenticating: purpose)
        guard let sealed = box.combined, sealed.count <= limit - reserve else {
            throw Failure.unavailable
        }
        let temporary = ".\(kind.rawValue)-\(checkpoint.id)"
        let fd = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { unlinkat(folder, temporary, 0) }
        let output = FileHandle(fileDescriptor: fd)
        defer { try? output.close() }
        try output.write(contentsOf: sealed)
        try output.synchronize()
        guard matchesDirectory(folder), matches(lock, folder, lockName),
            matches(fd, folder, temporary),
            try read(folder)?.id == expected
        else { throw Failure.conflict }
        let flags = expected == nil ? UInt32(RENAME_EXCL) : 0
        guard renameatx_np(folder, temporary, folder, name, flags) == 0,
            fsync(folder) == 0
        else { throw Failure.unavailable }
    }
}
