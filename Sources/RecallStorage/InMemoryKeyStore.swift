import Foundation

/// A key store that only lives in memory. Use it in tests.
///
/// The keys disappear when the object goes away, which is what a test wants.
public final class InMemoryKeyStore: KeyStore {
    private var keys: [KeyName: Data] = [:]

    /// `key` is the database key to start with, if any.
    public init(key: Data? = nil) {
        keys[.database] = key
    }

    public func readKey(named name: KeyName) throws -> Data? {
        keys[name]
    }

    public func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        guard keys[name] == nil else { return false }
        keys[name] = key
        return true
    }
}
