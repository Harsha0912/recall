import FluidAudio
import Foundation

public actor FluidOfflineDiarizer: Diarizer {
    public static let modelName = "speaker diarization (offline)"

    private let progress: ModelProgressHandler?
    private var manager: SharedManager?
    private var lastFailure: (date: Date, error: TranscriptionError)?

    public init(progress: ModelProgressHandler? = nil) {
        self.progress = progress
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
            let loaded = SharedManager(value: OfflineDiarizerManager(config: .default))
            try await loaded.value.prepareModels()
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
