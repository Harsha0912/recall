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
        exclusions: LiveExclusions? = nil,
        store: MomentStore? = nil,
        frames: RecentFrames? = nil,
        shortestUpdateGap: TimeInterval = 0
    ) throws -> CapturePipeline {
        let exclusions = exclusions ?? LiveExclusions(config.exclusions)
        var reader = AccessibilityReader(
            live: exclusions,
            detection: BrowserDetection(config: config)
        )
        reader.verification = frames?.verification
        return CapturePipeline(
            provider: reader,
            store: try store ?? openMoments(in: config.dataDirectory),
            live: exclusions,
            ocr: frames.map { OCRFallback(pixels: $0) },
            shortestUpdateGap: shortestUpdateGap
        )
    }

    private static func openMoments(in directory: URL) throws -> MomentStore {
        try RecallDatabase.open(in: directory, keyStore: KeychainKeyStore()).moments
    }
}
