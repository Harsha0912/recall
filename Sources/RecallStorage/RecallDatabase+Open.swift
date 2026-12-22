import Darwin
import Foundation

extension RecallDatabase {
    public static let fileName = "recall.db"

    public static func open(
        in directory: URL,
        keyStore: KeyStore,
        creates: Bool = true,
        needsHistory: Bool = false,
        isAutomatic: Bool = false,
        upgrade: DatabaseUpgrade = DatabaseUpgrade()
    ) throws -> RecallDatabase {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        let databaseURL = directory.appendingPathComponent(fileName)
        if creates, !fileManager.fileExists(atPath: databaseURL.path) {
            try ProcessLock.schema.held(
                in: directory,
                timeout: .infinity,
                whileWaiting: { DatabaseUpgrade.reportWaiting(in: directory) }
            ) {
                try createDatabaseFileIfMissing(at: databaseURL)
            }
        }
        let database = try RecallDatabase(
            databaseURL: databaseURL,
            keyStore: keyStore,
            creates: creates,
            needsHistory: needsHistory,
            isAutomatic: isAutomatic,
            upgrade: upgrade
        )
        for suffix in ["", "-wal", "-shm"] {
            let path = databaseURL.path + suffix
            if fileManager.fileExists(atPath: path) {
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            }
        }
        return database
    }

    static func createDatabaseFileIfMissing(at url: URL) throws {
        let descriptor = Darwin.open(
            url.path,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode_t(0o600)
        )
        guard descriptor >= 0 else {
            let code = errno
            guard code == EEXIST else {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            var entry = stat()
            guard lstat(url.path, &entry) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard entry.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EEXIST) }
            return
        }
        guard Darwin.close(descriptor) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    public static func openExisting(
        in directory: URL,
        keyStore: KeyStore,
        needsHistory: Bool = false,
        isAutomatic: Bool = false,
        upgrade: DatabaseUpgrade = DatabaseUpgrade()
    ) throws -> RecallDatabase? {
        let databaseURL = directory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            return nil
        }
        return try open(
            in: directory,
            keyStore: keyStore,
            creates: false,
            needsHistory: needsHistory,
            isAutomatic: isAutomatic,
            upgrade: upgrade
        )
    }
}
