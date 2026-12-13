import Foundation
import RecallCore
import RecallKeychain
import RecallScreen
import RecallStorage

extension MomentStore {
    public static let fileName = RecallDatabase.fileName

    public static func open(
        in directory: URL,
        keyStore: KeyStore = KeychainKeyStore()
    ) throws -> MomentStore {
        try RecallDatabase.open(in: directory, keyStore: keyStore).moments
    }

    public static func openExisting(
        in directory: URL,
        keyStore: KeyStore = KeychainKeyStore()
    ) throws -> MomentStore? {
        try RecallDatabase.openExisting(in: directory, keyStore: keyStore)?.moments
    }
}

extension CapturePipeline {
    public static func live(
        config: RecallConfig,
        store: MomentStore? = nil,
        frames: RecentFrames? = nil
    ) throws -> CapturePipeline {
        CapturePipeline(
            provider: AccessibilityReader(
                exclusions: config.exclusions,
                detection: BrowserDetection(config: config)
            ),
            store: try store ?? MomentStore.open(in: config.dataDirectory),
            exclusions: config.exclusions,
            ocr: frames.map { OCRFallback(pixels: $0) }
        )
    }
}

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
        let mediaFiles = LazyMediaFiles(dataDirectory: config.dataDirectory, keyStore: keyStore)
        DispatchQueue.global(qos: .utility).async {
            _ = try? sweepOnStartup(
                database: database,
                directory: config.dataDirectory,
                mediaFiles: mediaFiles
            )
        }
        return CaptureContext(
            config: config,
            hardware: HardwareTier.current(),
            database: database,
            mediaFiles: mediaFiles
        )
    }

    static func sweepOnStartup(
        database: RecallDatabase,
        directory: URL,
        mediaFiles: LazyMediaFiles
    ) throws -> MediaSweepReport {
        let sweep = MediaSweep(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: directory),
            mediaFiles: mediaFiles
        )
        let protected = (try? DriveSettings.protectsRecordings(in: directory)) ?? true
        return try sweep.run(preservingCutShortRows: protected)
    }
}
