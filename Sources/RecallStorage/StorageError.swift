import Foundation

public enum StorageError: Error, Equatable {
    case wrongKey
    case badKeyLength(Int)
    case notSQLCipher
    case unknownSchemaVersion(Int)
    case sqlite(code: Int32, message: String)
    case keychain(status: Int32)
    case corruptRow(String)
    case keyMissingForExistingDatabase(path: String)
    case keyNotSaved(name: String)
    case keyLockFailed(path: String, errno: Int32)
}

extension StorageError: CustomStringConvertible {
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
