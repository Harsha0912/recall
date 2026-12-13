import Foundation

public struct ProcessLock: Sendable {
    public let fileName: String

    public static let keyCreation = ProcessLock(fileName: "recall.db-keys.lock")
    public static let schema = ProcessLock(fileName: "recall.db-schema.lock")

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
}
