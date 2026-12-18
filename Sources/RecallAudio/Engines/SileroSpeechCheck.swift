import FluidAudio
import Foundation

public actor SileroSpeechCheck: SpeechCheck, DetailedSpeechCheck {
    public static let threshold: Float = 0.5
    public static let retryDelay: TimeInterval = 300
    public nonisolated let windowSamples = VadManager.chunkSize

    typealias Detector = @Sendable ([Float]) async throws -> Bool

    private let load: @Sendable () async throws -> Detector
    private var detector: Detector?
    private var loading: Task<Detector, Error>?
    private var failedAt: Date?

    public init() {
        load = {
            let manager = try await VadManager(config: VadConfig(defaultThreshold: Self.threshold))
            return { samples in
                let windows = try await manager.process(samples)
                return windows.contains { $0.probability >= Self.threshold }
            }
        }
    }

    init(load: @escaping @Sendable () async throws -> Detector) {
        self.load = load
    }

    public func verdict(on samples: [Float]) async -> SpeechVerdict {
        await outcome(on: samples).verdict
    }

    func outcome(on samples: [Float]) async -> SpeechOutcome {
        guard let detect = await loadedDetector() else { return .unavailable }
        do {
            return try await detect(samples) ? .speech : .noSpeech
        } catch {
            AudioLog.logger.error(
                "speech check failed: \(String(describing: error), privacy: .public)"
            )
            return .failed
        }
    }

    private func loadedDetector() async -> Detector? {
        if let detector {
            return detector
        }
        if let failedAt, Date().timeIntervalSince(failedAt) < Self.retryDelay {
            return nil
        }
        if let loading { return try? await loading.value }
        let task = Task { try await load() }
        loading = task
        defer { loading = nil }
        do {
            let loaded = try await task.value
            detector = loaded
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
