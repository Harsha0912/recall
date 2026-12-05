import Foundation

public final class InMemoryKeyStore: KeyStore {
    private var keys: [KeyName: Data] = [:]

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
