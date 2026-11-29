import FluidAudio
import Foundation

/// Speaker labels for a whole finished recording with FluidAudio's offline
/// pipeline: pyannote segmentation, WeSpeaker embeddings, then VBx
/// clustering over the entire recording at once.
///
/// bench/ measured it at 26.9% diarization error on a hard 4-person meeting,
/// finding all 4 speakers, against 34.4% and 5 speakers for the live
/// `FluidDiarizer`. It needs all the audio up front, so it labels whole
/// files in `recall transcribe <file>` and finished stretches of live audio
/// in `TranscriptionPipeline`, never single chunks.
///
/// Each call labels its audio on its own, so IDs are not kept across calls.
/// `SpeakerRelabel` maps them back onto the names already in use.
///
/// The models are let go after each call. On this Mac they added about
/// 770 MB at their peak on a 10-minute stretch, and loading them again takes
/// under a second, so holding them between stretches 10 minutes apart would
/// cost an 8 GB Mac memory for nothing.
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

    /// FluidAudio's manager is a class that Swift cannot prove safe to send
    /// to another thread. Only this actor uses it, one recording at a time,
    /// so this wrapper tells Swift to allow it.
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
            // FluidAudio's offline loader reports no download progress, so
            // say once that it may take a moment.
            progress?(Self.modelName, 0)
            let loaded = SharedManager(value: OfflineDiarizerManager(config: .default))
            try await loaded.value.prepareModels()
            progress?(Self.modelName, 1)
            // Actor reentrancy: another call may have finished loading while
            // this one waited.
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
