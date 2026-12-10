import Foundation
import RecallKeychain
import RecallStorage

extension RecallDatabase {
    public static func open(in directory: URL) throws -> RecallDatabase {
        try open(in: directory, keyStore: KeychainKeyStore())
    }

    public static func openExisting(in directory: URL) throws -> RecallDatabase? {
        try openExisting(in: directory, keyStore: KeychainKeyStore())
    }
}

extension EncryptedFileStore {
    public static func open(in dataDirectory: URL) throws -> EncryptedFileStore {
        try open(in: dataDirectory, keyStore: KeychainKeyStore())
    }
}
