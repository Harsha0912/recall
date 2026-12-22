import Foundation
import RecallCore
import RecallKeychain
import RecallScreen
import RecallStorage

extension CaptureContext {
    public static func live(
        config: RecallConfig,
        interactive: Bool = true,
        reopening: StartupRecovery? = nil,
        upgrade: DatabaseUpgrade = DatabaseUpgrade()
    ) throws -> CaptureContext {
        let keyStore = KeychainKeyStore(allowsInteraction: interactive)
        let database = try openDatabase(
            in: config.dataDirectory,
            keyStore: keyStore,
            reopening: reopening,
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

    static func openDatabase(
        in directory: URL,
        keyStore: KeyStore,
        reopening: StartupRecovery?,
        upgrade: DatabaseUpgrade = DatabaseUpgrade()
    ) throws -> RecallDatabase {
        guard let reopening else {
            return try RecallDatabase.open(in: directory, keyStore: keyStore, upgrade: upgrade)
        }
        guard reopening.findsSameDatabase,
            let database = try RecallDatabase.openExisting(
                in: directory,
                keyStore: keyStore,
                needsHistory: true,
                isAutomatic: true,
                upgrade: upgrade
            )
        else { throw StartupRecovery.DatabaseChanged() }
        guard reopening.findsSameDatabase else { throw StartupRecovery.DatabaseChanged() }
        guard try !database.hasLostItsMedia(in: directory, since: reopening.began) else {
            let file = directory.appendingPathComponent(RecallDatabase.fileName)
            throw StorageError.historyMissing(path: file.path)
        }
        return database
    }
}
