import FluidAudio
import Foundation

public actor FluidDiarizer: Diarizer {
    private let progress: ModelProgressHandler?
    private var manager: DiarizerManager?
    private var lastFailure: (date: Date, error: TranscriptionError)?

    public init(progress: ModelProgressHandler? = nil) {
        self.progress = progress
    }

    public static let modelName = "speaker diarization"

    public func prepare() async throws {
        _ = try await loadedManager()
    }

    public func speakerTurns(samples: [Float]) async throws -> [SpeakerTurn] {
        let manager = try await loadedManager()
        return try autoreleasepool {
            try manager.performCompleteDiarization(
                samples,
                sampleRate: AudioChunk.transcriptionSampleRate
            )
            .segments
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
    }

    private func loadedManager() async throws -> DiarizerManager {
        if let manager {
            return manager
        }
        if let lastFailure,
            Date().timeIntervalSince(lastFailure.date) < ParakeetEngine.retryDelay
        {
            throw lastFailure.error
        }
        do {
            let models = try await DiarizerModels.downloadIfNeeded(
                progressHandler: fluidProgress(progress, model: Self.modelName)
            )
            if let manager {
                return manager
            }
            let loaded = DiarizerManager(config: .default)
            loaded.initialize(models: models)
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
