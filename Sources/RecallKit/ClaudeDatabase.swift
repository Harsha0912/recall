import Foundation
import RecallCore
import RecallKeychain
import RecallStorage

extension RecallDatabase {
    public static func openForClaude(
        in directory: URL,
        keyStore: KeyStore = KeychainKeyStore(),
        upgrade: DatabaseUpgrade = .printing
    ) throws -> RecallDatabase? {
        let database = try openExisting(in: directory, keyStore: keyStore, upgrade: upgrade)
        return try database?.hiding(ConfigFile.load(dataDirectory: directory).claudeHidden)
    }
}
