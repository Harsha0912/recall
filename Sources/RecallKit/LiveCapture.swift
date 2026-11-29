import Foundation
import RecallCore
import RecallScreen
import RecallStorage

extension MomentStore {
    /// The database file name inside the data folder.
    public static let fileName = "recall.db"

    /// Opens the database inside `directory`, creating both on first use.
    ///
    /// The folder is created readable by this user only. The database is
    /// encrypted anyway, but other accounts on the Mac have no reason to
    /// even list it.
    public static func open(
        in directory: URL,
        keyStore: KeyStore = KeychainKeyStore()
    ) throws -> MomentStore {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return try MomentStore(
            databaseURL: directory.appendingPathComponent(fileName),
            keyStore: keyStore
        )
    }
}

extension CapturePipeline {
    /// The real pipeline: reads the screen through Accessibility and saves to
    /// the encrypted database in `config.dataDirectory`, with the key from
    /// the Keychain.
    public static func live(config: RecallConfig) throws -> CapturePipeline {
        CapturePipeline(
            provider: AccessibilityReader(exclusions: config.exclusions),
            store: try MomentStore.open(in: config.dataDirectory),
            exclusions: config.exclusions
        )
    }
}
