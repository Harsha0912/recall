import Foundation

/// A key store that only lives in memory. Use it in tests.
///
/// The key disappears when the object goes away, which is what a test wants.
public final class InMemoryKeyStore: KeyStore {
    private var key: Data?

    public init(key: Data? = nil) {
        self.key = key
    }

    public func readKey() throws -> Data? {
        key
    }

    public func writeKey(_ key: Data) throws {
        self.key = key
    }
}
