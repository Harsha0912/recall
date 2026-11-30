import CryptoKit
import Foundation

/// Which secret key a `KeyStore` call is about.
///
/// Recall keeps two random 256-bit keys: one for the database and one for
/// the encrypted audio and video files. Separate keys mean a bug in the file
/// code can never weaken the database, and the other way around. The raw
/// value is the Keychain account name.
public struct KeyName: RawRepresentable, Hashable, Sendable {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// Unlocks `recall.db`. This account name must never change, or the live
    /// database can no longer be opened.
    public static let database = KeyName(rawValue: "database-key")
    /// Encrypts the files under `<data folder>/media`.
    public static let media = KeyName(rawValue: "media-key")
}

/// Somewhere safe to keep Recall's encryption keys.
///
/// The real app uses the macOS Keychain (`KeychainKeyStore` in the
/// RecallKeychain module). Tests use `InMemoryKeyStore` so they never touch
/// the Keychain of the person running them.
///
/// There is no way to replace a saved key. A key that changes under data
/// already written with the old one makes that data unreadable for good.
public protocol KeyStore {
    /// Returns the saved key with this name, or nil if there is none yet.
    func readKey(named name: KeyName) throws -> Data?

    /// Saves `key` under `name` only if no key has that name yet.
    ///
    /// Returns false, and leaves the saved key alone, when one is already
    /// there: another process got there first.
    func addKey(_ key: Data, named name: KeyName) throws -> Bool
}

extension KeyStore {
    /// Returns the saved key. On first use, makes a new random key and saves it.
    ///
    /// Two processes can both find no key and both make one. Saving is
    /// add-only, so only one key is ever saved, and both return that saved
    /// key by reading it back. Callers that also decide whether a key may be
    /// made at all hold `ProcessLock.keyCreation` around this.
    public func loadOrCreateKey(named name: KeyName) throws -> Data {
        if let existing = try readKey(named: name) {
            return existing
        }
        _ = try addKey(DatabaseKey.random(), named: name)
        guard let saved = try readKey(named: name) else {
            throw StorageError.keyNotSaved(name: name.rawValue)
        }
        return saved
    }

    /// The database key. Kept so milestone 1 code reads the same.
    public func readKey() throws -> Data? {
        try readKey(named: .database)
    }

    /// The database key, made on first use.
    public func loadOrCreateKey() throws -> Data {
        try loadOrCreateKey(named: .database)
    }
}

/// Makes new random keys. Both of Recall's keys are this size.
public enum DatabaseKey {
    /// 32 bytes is 256 bits, the key size SQLCipher and AES-256 use.
    public static let byteCount = 32

    /// A new key from the system's secure random generator.
    public static func random() -> Data {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { bytes in Data(bytes) }
    }
}
