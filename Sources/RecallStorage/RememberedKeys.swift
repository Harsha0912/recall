import Foundation

public final class RememberedKeys: KeyStore, @unchecked Sendable {
    private let store: KeyStore & Sendable
    private let lock = NSLock()
    private var keys: [KeyName: Data] = [:]

    public init(_ store: KeyStore & Sendable) {
        self.store = store
    }

    public func readKey(named name: KeyName) throws -> Data? {
        try lock.withLock {
            if let key = keys[name] { return key }
            let key = try store.readKey(named: name)
            keys[name] = key
            return key
        }
    }

    public func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        try store.addKey(key, named: name)
    }
}
