import Foundation

/// A lock that only one process at a time can hold. Two Recall programs
/// starting together use it so they never both make a key, and never both
/// upgrade the database schema.
///
/// It is an exclusive `flock` on a small file in the data folder. The
/// kernel drops the lock when the holder closes the file or dies, so a
/// crash can never leave it stuck. An in-memory lock would not help here:
/// the app and `recall mcp` are separate processes.
///
/// The key lock works the same whatever stores the key (the Keychain, or a
/// file in tests), so the two-process tests prove the real logic.
public struct ProcessLock: Sendable {
    /// The lock file's name inside the data folder.
    public let fileName: String

    /// Held while deciding whether to make a key, and making it.
    public static let keyCreation = ProcessLock(fileName: "recall.db-keys.lock")
    /// Held while opening the database and upgrading its schema.
    public static let schema = ProcessLock(fileName: "recall.db-schema.lock")

    /// Runs `body` while holding this lock for `directory`, creating the
    /// folder (0700) and the lock file (0600) if needed. Blocks until the
    /// lock is free, so call it from a plain thread, not a Swift task.
    public func held<Result>(
        in directory: URL,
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
        while flock(descriptor, LOCK_EX) != 0 {
            // A signal can interrupt the wait. Anything else is a real error.
            guard errno == EINTR else {
                throw StorageError.keyLockFailed(path: path, errno: errno)
            }
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
