import FluidAudio
import Foundation

public actor SileroSpeechCheck: SpeechCheck, DetailedSpeechCheck {
    public static let threshold: Float = 0.5
    public static let retryDelay: TimeInterval = 300

    private var manager: VadManager?
    private var failedAt: Date?

    public init() {}

    public func verdict(on samples: [Float]) async -> SpeechVerdict {
        await outcome(on: samples).verdict
    }

    func outcome(on samples: [Float]) async -> SpeechOutcome {
        guard let manager = await loadedManager() else { return .unavailable }
        do {
            let windows = try await manager.process(samples)
            return windows.contains { $0.probability >= Self.threshold } ? .speech : .noSpeech
        } catch {
            AudioLog.logger.error(
                "speech check failed: \(String(describing: error), privacy: .public)"
            )
            return .failed
        }
    }

    private func loadedManager() async -> VadManager? {
        if let manager {
            return manager
        }
        if let failedAt, Date().timeIntervalSince(failedAt) < Self.retryDelay {
            return nil
        }
        do {
            let loaded = try await VadManager(config: VadConfig(defaultThreshold: Self.threshold))
            manager = loaded
            return loaded
        } catch {
            failedAt = Date()
            AudioLog.logger.error(
                "speech check model unavailable: \(String(describing: error), privacy: .public)"
            )
            return nil
        }
    }
}
