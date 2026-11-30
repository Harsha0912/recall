import Foundation
import RecallKeychain
import RecallStorage

// The real programs keep their keys in the Keychain. RecallStorage itself
// has no default key store, so storage code and its tests can never reach
// the Keychain by forgetting an argument. These shortcuts are for the app
// and the CLI only.

extension RecallDatabase {
    /// `open(in:keyStore:)` with the keys in the Keychain.
    public static func open(in directory: URL) throws -> RecallDatabase {
        try open(in: directory, keyStore: KeychainKeyStore())
    }

    /// `openExisting(in:keyStore:)` with the keys in the Keychain.
    public static func openExisting(in directory: URL) throws -> RecallDatabase? {
        try openExisting(in: directory, keyStore: KeychainKeyStore())
    }
}

extension EncryptedFileStore {
    /// `open(in:keyStore:)` with the media key in the Keychain.
    public static func open(in dataDirectory: URL) throws -> EncryptedFileStore {
        try open(in: dataDirectory, keyStore: KeychainKeyStore())
    }
}
