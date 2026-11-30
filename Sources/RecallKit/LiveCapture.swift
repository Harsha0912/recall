import Foundation
import RecallCore
import RecallKeychain
import RecallScreen
import RecallStorage

extension MomentStore {
    /// The database file name inside the data folder.
    public static let fileName = RecallDatabase.fileName

    /// `RecallDatabase.open(in:)`, for code that only needs moments.
    public static func open(
        in directory: URL,
        keyStore: KeyStore = KeychainKeyStore()
    ) throws -> MomentStore {
        try RecallDatabase.open(in: directory, keyStore: keyStore).moments
    }

    /// `RecallDatabase.openExisting(in:)`, for code that only needs moments.
    public static func openExisting(
        in directory: URL,
        keyStore: KeyStore = KeychainKeyStore()
    ) throws -> MomentStore? {
        try RecallDatabase.openExisting(in: directory, keyStore: keyStore)?.moments
    }
}

extension CapturePipeline {
    /// The real pipeline: reads the screen through Accessibility and saves to
    /// `store`, by default the encrypted database in `config.dataDirectory`
    /// with the key from the Keychain.
    public static func live(config: RecallConfig, store: MomentStore? = nil) throws
        -> CapturePipeline
    {
        CapturePipeline(
            provider: AccessibilityReader(exclusions: config.exclusions),
            store: try store ?? MomentStore.open(in: config.dataDirectory),
            exclusions: config.exclusions
        )
    }
}

extension CaptureContext {
    /// The context the app runs with: settings from `config.json`, the
    /// database in the data folder, and the Keychain for both keys.
    public static func live(config: RecallConfig) throws -> CaptureContext {
        let keyStore = KeychainKeyStore()
        return CaptureContext(
            config: config,
            hardware: HardwareTier.current(),
            database: try RecallDatabase.open(in: config.dataDirectory, keyStore: keyStore),
            mediaFiles: LazyMediaFiles(dataDirectory: config.dataDirectory, keyStore: keyStore)
        )
    }
}
