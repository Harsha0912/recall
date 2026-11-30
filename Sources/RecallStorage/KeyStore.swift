import CryptoKit
import Foundation

public struct KeyName: RawRepresentable, Hashable, Sendable {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let database = KeyName(rawValue: "database-key")
    public static let media = KeyName(rawValue: "media-key")
}

public protocol KeyStore {
    func readKey(named name: KeyName) throws -> Data?

    func addKey(_ key: Data, named name: KeyName) throws -> Bool
}

extension KeyStore {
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

    public func readKey() throws -> Data? {
        try readKey(named: .database)
    }

    public func loadOrCreateKey() throws -> Data {
        try loadOrCreateKey(named: .database)
    }
}

public enum DatabaseKey {
    public static let byteCount = 32

    public static func random() -> Data {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { bytes in Data(bytes) }
    }
}
