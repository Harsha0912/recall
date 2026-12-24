import Foundation

public struct ProcessLock: Sendable {
    public let fileName: String

    package static let updateGuard = ProcessLock(fileName: "update-guard.lock")
    package static let driveForget = ProcessLock(fileName: "google-drive-forget.lock")
    package static let fullBackup = ProcessLock(fileName: "full-backup.json.lock")
    public static let keyCreation = ProcessLock(fileName: "recall.db-keys.lock")
    static let newFile = ProcessLock(fileName: "recall-new-file.lock")
    public static let schema = ProcessLock(fileName: "recall.db-schema.lock")
    package static let recordings = ProcessLock(fileName: "full-backup-recordings.lock")
    package static let speechModel = ProcessLock(fileName: ".recall-new-speech-model.lock")
    static let purge = ProcessLock(fileName: "recall.db-purge.lock")

    public func isHeld(in directory: URL) -> Bool {
        let path = directory.appendingPathComponent(fileName).path
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return errno == EWOULDBLOCK }
        flock(descriptor, LOCK_UN)
        return false
    }

    public func held<Result>(
        in directory: URL,
        timeout: TimeInterval = 30,
        whileWaiting: () -> Void = {},
        _ body: () throws -> Result
    ) throws -> Result {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let path = directory.appendingPathComponent(fileName).path
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw StorageError.keyLockFailed(path: path, errno: errno)
        }
        defer { close(descriptor) }
        try lock(descriptor, path: path, timeout: timeout, whileWaiting: whileWaiting)
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    private func lock(
        _ descriptor: Int32,
        path: String,
        timeout: TimeInterval,
        poll: useconds_t = 50_000,
        whileWaiting: () -> Void
    ) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var reported = false
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                throw StorageError.keyLockFailed(path: path, errno: code)
            }
            if !reported {
                whileWaiting()
                reported = true
            }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw StorageError.lockWaitTimedOut(path: path, seconds: timeout)
            }
            usleep(poll)
        }
    }
}

package final class HeldLock: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32

    fileprivate init(_ descriptor: Int32) { self.descriptor = descriptor }

    deinit { release() }

    package func release() {
        lock.withLock {
            guard descriptor >= 0 else { return }
            flock(descriptor, LOCK_UN)
            close(descriptor)
            descriptor = -1
        }
    }
}

extension ProcessLock {
    package func take(in directory: URL) throws -> HeldLock? {
        let path = directory.appendingPathComponent(fileName).path
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw StorageError.keyLockFailed(path: path, errno: errno)
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            guard code == EWOULDBLOCK else {
                throw StorageError.keyLockFailed(path: path, errno: code)
            }
            return nil
        }
        return HeldLock(descriptor)
    }
}

extension ProcessLock {
    package static func withConfigurationLock<Result>(
        in directory: URL,
        timeout: TimeInterval = 0,
        _ body: () throws -> Result
    ) throws -> Result {
        try ProcessLock(fileName: "config.json.lock")
            .heldOnRegularFile(in: directory, timeout: timeout, poll: 50_000, body)
    }

    package static func withControlLock<Result>(
        in directory: URL,
        timeout: TimeInterval,
        _ body: () throws -> Result
    ) throws -> Result {
        try ProcessLock(fileName: "control.json.lock")
            .heldOnRegularFile(in: directory, timeout: timeout, poll: 2_000, body)
    }

    private func heldOnRegularFile<Result>(
        in directory: URL,
        timeout: TimeInterval,
        poll: useconds_t,
        _ body: () throws -> Result
    ) throws -> Result {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let path = directory.appendingPathComponent(fileName, isDirectory: false).path
        var entry = stat()
        if lstat(path, &entry) == 0 {
            guard entry.st_mode & S_IFMT == S_IFREG, entry.st_nlink == 1 else {
                throw StorageError.keyLockFailed(path: path, errno: EINVAL)
            }
        } else if errno != ENOENT {
            throw StorageError.keyLockFailed(path: path, errno: errno)
        }
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StorageError.keyLockFailed(path: path, errno: errno) }
        defer { close(fd) }
        do {
            try lock(fd, path: path, timeout: timeout, poll: poll, whileWaiting: {})
        } catch StorageError.lockWaitTimedOut {
            throw StorageError.keyLockFailed(path: path, errno: EWOULDBLOCK)
        }
        defer { flock(fd, LOCK_UN) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
            opened.st_nlink == 1, opened.st_uid == geteuid(), lstat(path, &entry) == 0,
            entry.st_dev == opened.st_dev, entry.st_ino == opened.st_ino
        else { throw StorageError.keyLockFailed(path: path, errno: EINVAL) }
        return try body()
    }
}
