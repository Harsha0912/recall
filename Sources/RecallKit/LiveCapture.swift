import Foundation
import RecallCore
import RecallKeychain
import RecallScreen
import RecallStorage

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
            store: try store ?? openMoments(in: config.dataDirectory),
            exclusions: config.exclusions,
            ocr: frames.map { OCRFallback(pixels: $0) }
        )
    }

    private static func openMoments(in directory: URL) throws -> MomentStore {
        try RecallDatabase.open(in: directory, keyStore: KeychainKeyStore()).moments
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
        let sweep = MediaSweep(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: config.dataDirectory),
            mediaFiles: mediaFiles
        )
        DispatchQueue.global(qos: .utility).async { _ = try? sweep.run() }
        return CaptureContext(
            config: config,
            hardware: HardwareTier.current(),
            database: database,
            mediaFiles: mediaFiles
        )
    }
}
