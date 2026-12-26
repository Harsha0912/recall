import Darwin
import Foundation

package final class BackupStaging: @unchecked Sendable {
    package static let folderName = "backup-staging"
    private static let lockName = "recall-backup.lock"

    let folder: URL
    private(set) var descriptor: Int32

    init(in dataDirectory: URL) throws {
        let files = FileManager.default
        let owned = [FileAttributeKey.posixPermissions: 0o700]
        try files.createDirectory(
            at: dataDirectory,
            withIntermediateDirectories: true,
            attributes: owned
        )
        let lock = dataDirectory.appendingPathComponent(Self.lockName).path
        let descriptor = open(lock, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw StorageError.keyLockFailed(path: lock, errno: errno) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw HistoryBackupError.anotherIsRunning
        }
        self.descriptor = descriptor
        folder = dataDirectory.appendingPathComponent(Self.folderName, isDirectory: true)
        try Self.empty(folder)
        try files.createDirectory(
            at: folder,
            withIntermediateDirectories: false,
            attributes: owned
        )
    }

    static func clearLeftovers(in dataDirectory: URL) {
        let folder = dataDirectory.appendingPathComponent(folderName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try? BackupStaging(in: dataDirectory).finish()
    }

    deinit { finish() }

    func finish() {
        guard descriptor >= 0 else { return }
        try? Self.empty(folder)
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }

    func write(_ data: Data, to name: String) throws -> URL {
        let file = url(name)
        try? FileManager.default.removeItem(at: file)
        let output = try EncryptedFileStore.createPrivateFile(at: file)
        defer { try? output.close() }
        try output.write(contentsOf: data)
        return file
    }

    func fetch(_ file: BackupFile, from store: any BackupStore, limit: Int64) async throws
        -> Data
    {
        guard file.bytes <= limit else { throw HistoryBackupError.damaged }
        let target = url("download")
        try? FileManager.default.removeItem(at: target)
        defer { try? FileManager.default.removeItem(at: target) }
        try await store.get(file.name, to: target)
        let size = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard Int64(size) == file.bytes else { throw HistoryBackupError.damaged }
        return try Data(contentsOf: target)
    }

    func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    private static func empty(_ folder: URL) throws {
        do {
            try FileManager.default.removeItem(at: folder)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }
}
