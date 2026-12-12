import Foundation
import RecallKeychain
import RecallStorage

extension RecallDatabase {
    public static func open(
        in directory: URL,
        upgrade: DatabaseUpgrade = .printing
    ) throws -> RecallDatabase {
        try open(in: directory, keyStore: KeychainKeyStore(), upgrade: upgrade)
    }

    public static func openExisting(
        in directory: URL,
        upgrade: DatabaseUpgrade = .printing
    ) throws -> RecallDatabase? {
        try openExisting(in: directory, keyStore: KeychainKeyStore(), upgrade: upgrade)
    }
}

extension DatabaseUpgrade {
    public static let printing = DatabaseUpgrade(progress: { step in
        let end = step.done >= step.total ? "\n" : ""
        FileHandle.standardError.write(Data("\r\(step.line)\(end)".utf8))
    })
}

extension EncryptedFileStore {
    public static func open(in dataDirectory: URL) throws -> EncryptedFileStore {
        try open(in: dataDirectory, keyStore: KeychainKeyStore())
    }
}
