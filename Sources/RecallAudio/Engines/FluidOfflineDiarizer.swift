import CoreML
import FluidAudio
import Foundation

public actor FluidOfflineDiarizer: Diarizer {
    public static let modelName = "speaker diarization (offline)"

    static let windowsPerBatch = 8

    static var config: OfflineDiarizerConfig {
        var config = OfflineDiarizerConfig.default
        config.segmentation.batchSize = windowsPerBatch
        return config
    }

    static func modelConfiguration(wholeFile: Bool) -> MLModelConfiguration {
        let configuration = MLModelConfiguration()
        if #available(macOS 15, *), !wholeFile {
            configuration.computeUnits = .cpuAndNeuralEngine
        }
        return configuration
    }

    typealias Load = @Sendable (OfflineDiarizerManager, MLModelConfiguration) async throws -> Void

    private let progress: ModelProgressHandler?
    private let wholeFile: Bool
    private let load: Load
    private var manager: SharedManager?
    private var lastFailure: (date: Date, error: TranscriptionError)?

    public init(wholeFile: Bool = false, progress: ModelProgressHandler? = nil) {
        self.init(
            wholeFile: wholeFile,
            progress: progress,
            load: { manager, configuration in
                try await manager.prepareModels(configuration: configuration)
            }
        )
    }

    init(wholeFile: Bool, progress: ModelProgressHandler? = nil, load: @escaping Load) {
        self.wholeFile = wholeFile
        self.progress = progress
        self.load = load
    }

    public func prepare() async throws {
        _ = try await loadedManager()
    }

    public func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        let manager = try await loadedManager()
        self.manager = nil
        let result = try await manager.value.process(audio: samples)
        return result.segments
            .filter { !$0.speakerId.isEmpty }
            .map {
                SpeakerTurn(
                    start: TimeInterval($0.startTimeSeconds),
                    end: TimeInterval($0.endTimeSeconds),
                    speakerID: $0.speakerId
                )
            }
            .sorted { $0.start < $1.start }
    }

    private struct SharedManager: @unchecked Sendable {
        let value: OfflineDiarizerManager
    }

    private func loadedManager() async throws -> SharedManager {
        if let manager {
            return manager
        }
        if let lastFailure,
            Date().timeIntervalSince(lastFailure.date) < ParakeetEngine.retryDelay
        {
            throw lastFailure.error
        }
        do {
            progress?(Self.modelName, 0)
            let loaded = SharedManager(value: OfflineDiarizerManager(config: Self.config))
            try await load(loaded.value, Self.modelConfiguration(wholeFile: wholeFile))
            progress?(Self.modelName, 1)
            if let manager {
                return manager
            }
            manager = loaded
            return loaded
        } catch {
            let failure = TranscriptionError.modelUnavailable(
                model: Self.modelName,
                reason: error.localizedDescription
            )
            lastFailure = (Date(), failure)
            throw failure
        }
    }
}
