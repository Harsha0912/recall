import Foundation
import RecallCore
import RecallKeychain
import RecallScreen
import RecallStorage

extension VerificationLaunch {
    package func browserVerification() -> BrowserReadCounts? {
        omitsMicrophone ? BrowserReadCounts() : nil
    }
}

extension CapturePipeline {
    public static func live(
        config: RecallConfig,
        store: MomentStore? = nil,
        frames: RecentFrames? = nil
    ) throws -> CapturePipeline {
        var reader = AccessibilityReader(
            exclusions: config.exclusions,
            detection: BrowserDetection(config: config)
        )
        reader.verification = frames?.verification
        return CapturePipeline(
            provider: reader,
            store: try store ?? openMoments(in: config.dataDirectory),
            exclusions: config.exclusions,
            ocr: frames.map { OCRFallback(pixels: $0) },
            shortestUpdateGap: 30
        )
    }

    private static func openMoments(in directory: URL) throws -> MomentStore {
        try RecallDatabase.open(in: directory, keyStore: KeychainKeyStore()).moments
    }
}
