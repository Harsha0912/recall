import Foundation
import SQLCipher

public enum StorageError: Error, Equatable {
    case invalidDeletionRange
    case wrongKey
    case badKeyLength(Int)
    case keyNotAccepted(code: Int32, message: String)
    case notSQLCipher
    case unknownSchemaVersion(Int)
    case sqlite(code: Int32, message: String)
    case keychain(status: Int32)
    case corruptRow(String)
    case keyMissingForExistingDatabase(path: String)
    case historyMissing(path: String)
    case keyNotSaved(name: String)
    case keyLockFailed(path: String, errno: Int32)
    case lockWaitTimedOut(path: String, seconds: Double)
    case databaseInUseDuringUpgrade(path: String)
    case upgradeBackupFailed(path: String, reason: String)
    case upgradeNotAllowedHere(path: String)

    package var isDiskFull: Bool {
        guard case .sqlite(let code, _) = self else { return false }
        return code & 0xff == SQLITE_FULL
    }

    package var canClear: Bool {
        switch self {
        case .sqlite(let code, _):
            [SQLITE_BUSY, SQLITE_LOCKED, SQLITE_FULL, SQLITE_IOERR, SQLITE_CANTOPEN]
                .contains(code & 0xff)
        case .databaseInUseDuringUpgrade, .lockWaitTimedOut: true
        case .keyLockFailed(_, let code): code == ENOSPC
        default: false
        }
    }
}

extension StorageError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .invalidDeletionRange:
            return "The deletion interval must end after it starts."
        case .wrongKey:
            return "The key in the Keychain does not open this database."
        case .badKeyLength(0):
            return "The database key is empty, so Recall did not try to open the database."
        case .badKeyLength(let count):
            return "The database key is \(count) bytes long instead of 32."
        case .keyNotAccepted(let code, let message):
            return """
                SQLCipher did not accept the 32-byte database key (SQLite error \(code): \
                \(message)). The key had the right length, so the failure is inside SQLCipher.
                """
        case .notSQLCipher:
            return "Recall was built against plain SQLite, which cannot encrypt. Rebuild it."
        case .unknownSchemaVersion(let version):
            return "The database was made by a newer Recall (schema \(version)). Update Recall."
        case .sqlite(let code, let message):
            return "SQLite error \(code): \(message)"
        case .historyMissing(let path):
            return "The database at \(path) lost its history, so Recall stopped."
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
        case .lockWaitTimedOut(let path, let seconds):
            return """
                Waited \(Int(seconds)) seconds for \(path), which another Recall process still \
                holds. It may be waiting on a Keychain password prompt. Answer the prompt or \
                quit the other Recall process, then try again.
                """
        case .databaseInUseDuringUpgrade(let path):
            return """
                This Recall needs to upgrade \(path), and another process still has it open, \
                most likely an older Recall.app or a recall command. Quit Recall and any recall \
                command, then start this one again. Nothing was changed.
                """
        case .upgradeNotAllowedHere(let path):
            return "\(path) needs an upgrade. Open Recall to do it. Nothing was changed."
        case .upgradeBackupFailed(let path, let reason):
            return """
                This Recall needs to upgrade its database and copies it to \(path) first. \
                The copy failed: \(reason). Nothing was changed. Free some disk space and \
                start Recall again.
                """
        }
    }
}
