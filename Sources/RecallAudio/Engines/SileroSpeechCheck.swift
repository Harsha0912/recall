import FluidAudio
import Foundation

public actor SileroSpeechCheck: SpeechCheck, DetailedSpeechCheck {
    public static let threshold: Float = 0.5
    public static let retryDelay: TimeInterval = 300
    public static let patience: Duration = .seconds(5)
    public nonisolated let windowSamples = VadManager.chunkSize

    typealias Detector = @Sendable ([Float]) async throws -> Bool

    private let load: @Sendable () async throws -> Detector
    private var detector: Detector?
    private let patience: Duration
    private let retryDelay: TimeInterval
    private var isLoading = false
    private var stoppedWaiting = false
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var failedAt: Date?

    public init() {
        patience = Self.patience
        retryDelay = Self.retryDelay
        load = {
            let manager = try await VadManager(config: VadConfig(defaultThreshold: Self.threshold))
            return { samples in
                let windows = try await manager.process(samples)
                return windows.contains { $0.probability >= Self.threshold }
            }
        }
    }

    init(
        patience: Duration = SileroSpeechCheck.patience,
        retryDelay: TimeInterval = SileroSpeechCheck.retryDelay,
        load: @escaping @Sendable () async throws -> Detector
    ) {
        self.patience = patience
        self.retryDelay = retryDelay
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
        if let failedAt, Date().timeIntervalSince(failedAt) < retryDelay {
            return nil
        }
        if !isLoading { startLoading() }
        guard !stoppedWaiting else { return nil }
        await waitForLoad()
        if detector == nil, isLoading, !stoppedWaiting {
            stoppedWaiting = true
            AudioLog.logger.error("speech check model is slow to load, saving sound without it")
        }
        return detector
    }

    private func startLoading() {
        isLoading = true
        stoppedWaiting = false
        Task {
            do {
                detector = try await load()
            } catch {
                failedAt = Date()
                AudioLog.logger.error(
                    "speech check model unavailable: \(String(describing: error), privacy: .public)"
                )
            }
            isLoading = false
            let all = waiting.values
            waiting = [:]
            all.forEach { $0.resume() }
        }
    }

    private func waitForLoad() async {
        let id = UUID()
        await withCheckedContinuation { continuation in
            waiting[id] = continuation
            Task {
                try? await Task.sleep(for: patience * 1000)
                waiting.removeValue(forKey: id)?.resume()
            }
        }
    }
}
