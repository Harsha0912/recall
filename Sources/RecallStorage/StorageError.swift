import Foundation

/// Everything that can go wrong in RecallStorage.
public enum StorageError: Error, Equatable {
    /// The key did not decrypt the database file.
    case wrongKey
    /// The key was not 32 bytes long.
    case badKeyLength(Int)
    /// We linked against plain SQLite, which would silently skip encryption.
    case notSQLCipher
    /// The database file was made by a newer Recall than this one.
    case unknownSchemaVersion(Int)
    /// SQLite returned an error code. `message` is SQLite's own explanation.
    case sqlite(code: Int32, message: String)
    /// The Keychain returned an error. See `SecCopyErrorMessageString` for the code.
    case keychain(status: Int32)
    /// A row in the database could not be turned back into a `Moment`.
    case corruptRow(String)
    /// The database file has data but the key store has no key for it.
    ///
    /// A new key could never open the old file, so we stop instead of making
    /// one. Holds the path of the database file.
    case keyMissingForExistingDatabase(path: String)
    /// A new key was saved, but reading it straight back found nothing.
    case keyNotSaved(name: String)
    /// The lock file that keeps two processes from making two keys could
    /// not be opened or locked. Holds the path and the `errno` value.
    case keyLockFailed(path: String, errno: Int32)
}

extension StorageError: CustomStringConvertible {
    /// A sentence the app's menu and the CLI can show as is.
    public var description: String {
        switch self {
        case .wrongKey:
            return "The key in the Keychain does not open this database."
        case .badKeyLength(let count):
            return "The database key is \(count) bytes long instead of 32."
        case .notSQLCipher:
            return "Recall was built against plain SQLite, which cannot encrypt. Rebuild it."
        case .unknownSchemaVersion(let version):
            return "The database was made by a newer Recall (schema \(version)). Update Recall."
        case .sqlite(let code, let message):
            return "SQLite error \(code): \(message)"
        case .keychain(let status):
            return "Keychain error \(status)."
        case .corruptRow(let id):
            return "A saved moment could not be read back (\(id))."
        case .keyMissingForExistingDatabase(let path):
            return """
                \(path) exists, but the Keychain has no "Recall database key" for it. \
                Recall did not make a new key, because a new key can never open the old file. \
                Restore the key from a backup, or move the file away to start a new history.
                """
        case .keyNotSaved(let name):
            return "Recall saved a new \(name) in the Keychain but could not read it back."
        case .keyLockFailed(let path, let code):
            return "Could not lock \(path): \(String(cString: strerror(code)))."
        }
    }
}
