import FluidAudio
import Foundation

/// Speaker labels with FluidAudio's diarizer: pyannote segmentation finds
/// who speaks when inside 10-second windows, and WeSpeaker embeddings (a
/// voice fingerprint per speaker) are matched against the voices heard
/// before.
///
/// FluidAudio's `SpeakerManager` keeps those fingerprints for as long as
/// this object lives, so a voice keeps its ID from one chunk to the next.
/// That is why each stream gets its own diarizer: mic voices and call voices
/// are never mixed up. bench/ measured this streaming setup at 34% diarization
/// error on a hard 4-person meeting, finding 5 speakers instead of 4. Speech
/// where two people talk at once is the biggest part of that error.
///
/// The models (about 35 MB) download on first use into FluidAudio's folder,
/// like `ParakeetEngine`.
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
        let result = try manager.performCompleteDiarization(
            samples,
            sampleRate: AudioChunk.transcriptionSampleRate
        )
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
            // Actor reentrancy: another call may have finished loading while
            // this one waited for the download.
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
