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
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            whileWaiting()
        }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else {
                throw StorageError.keyLockFailed(path: path, errno: errno)
            }
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
