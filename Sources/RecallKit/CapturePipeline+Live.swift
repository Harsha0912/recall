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
