import Foundation
import RecallCore
import RecallKeychain
import RecallScreen
import RecallStorage

extension CaptureContext {
    public static func live(
        config: RecallConfig,
        interactive: Bool = true,
        upgrade: DatabaseUpgrade = DatabaseUpgrade()
    ) throws -> CaptureContext {
        let keyStore = KeychainKeyStore(allowsInteraction: interactive)
        let database = try RecallDatabase.open(
            in: config.dataDirectory,
            keyStore: keyStore,
            upgrade: upgrade
        )
        var config = config
        config.claudeHidden = try ConfigFile.load(dataDirectory: config.dataDirectory).claudeHidden
        let mediaFiles = LazyMediaFiles(dataDirectory: config.dataDirectory, keyStore: keyStore)
        let sweep = MediaSweep(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: config.dataDirectory),
            mediaFiles: mediaFiles
        )
        let spared = CleanupDates.unsure(in: config.dataDirectory)
        DispatchQueue.global(qos: .utility).async { _ = try? sweep.run(sparing: spared) }
        return CaptureContext(
            config: config,
            hardware: HardwareTier.current(),
            database: database,
            mediaFiles: mediaFiles
        )
    }
}
