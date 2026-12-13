import Foundation

public struct ProcessLock: Sendable {
    public let fileName: String

    public static let keyCreation = ProcessLock(fileName: "recall.db-keys.lock")
    public static let schema = ProcessLock(fileName: "recall.db-schema.lock")
    public static let digestState = ProcessLock(fileName: "digest-status.json.lock")
    public static let digestDownload = ProcessLock(fileName: "digest-download.lock")
    public static let digestWorker = ProcessLock(fileName: "digest-worker.lock")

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
            usleep(50_000)
        }
    }

    public final class Held: @unchecked Sendable {
        private var descriptor: Int32

        init(descriptor: Int32) {
            self.descriptor = descriptor
        }

        public func release() {
            guard descriptor >= 0 else { return }
            flock(descriptor, LOCK_UN)
            close(descriptor)
            descriptor = -1
        }

        deinit {
            release()
        }
    }

    public func tryAcquire(in directory: URL) throws -> Held? {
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
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            guard code == EWOULDBLOCK else {
                throw StorageError.keyLockFailed(path: path, errno: code)
            }
            return nil
        }
        return Held(descriptor: descriptor)
    }
}

extension ProcessLock {
    package static func withConfigurationLock<Result>(
        in directory: URL,
        timeout: TimeInterval = 0,
        _ body: () throws -> Result
    ) throws -> Result {
        let config = ProcessLock(fileName: "config.json.lock")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let path = directory.appendingPathComponent(config.fileName, isDirectory: false).path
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
            try config.lock(fd, path: path, timeout: timeout, whileWaiting: {})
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
