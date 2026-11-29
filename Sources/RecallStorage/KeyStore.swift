import CryptoKit
import Foundation

/// Somewhere safe to keep the database encryption key.
///
/// The real app uses the macOS Keychain (`KeychainKeyStore`, coming in the
/// storage branch). Tests use `InMemoryKeyStore` so they never touch the
/// Keychain of the person running them.
public protocol KeyStore {
    /// Returns the saved key, or nil if there is none yet.
    func readKey() throws -> Data?

    /// Saves `key`, replacing any key already there.
    func writeKey(_ key: Data) throws
}

extension KeyStore {
    /// Returns the saved key. On first run, makes a new random key and saves it.
    public func loadOrCreateKey() throws -> Data {
        if let existing = try readKey() {
            return existing
        }
        let key = DatabaseKey.random()
        try writeKey(key)
        return key
    }
}

/// Makes new database keys.
public enum DatabaseKey {
    /// 32 bytes is 256 bits, the key size SQLCipher uses.
    public static let byteCount = 32

    /// A new key from the system's secure random generator.
    public static func random() -> Data {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { bytes in Data(bytes) }
    }
}
