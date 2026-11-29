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
}
