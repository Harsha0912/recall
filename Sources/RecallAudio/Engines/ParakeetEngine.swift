import FluidAudio
import Foundation
import RecallCore

/// Speech to text with NVIDIA's Parakeet TDT 0.6B, run on the Neural Engine
/// by FluidAudio.
///
/// The light tier gets v2 (English only) and the heavy tier v3 (25 European
/// languages). bench/ measured both at about 16% word error on a hard
/// meeting, about 160 times faster than real time, in under 300 MB.
///
/// The model downloads from Hugging Face on first use (no account) into
/// FluidAudio's own folder, `~/Library/Application Support/FluidAudio/Models`,
/// so the app and the CLI share one copy. Nothing loads until `prepare()`.
public actor ParakeetEngine: TranscriptionEngine {
    /// After a failed load, wait this long before trying the network again,
    /// so an offline Mac does not retry on every chunk.
    public static let retryDelay: TimeInterval = 60

    public nonisolated let tier: HardwareTier
    private let progress: ModelProgressHandler?
    private var manager: AsrManager?
    private var loading: Task<AsrManager, Error>?
    private var lastFailure: (date: Date, error: TranscriptionError)?

    public init(tier: HardwareTier, progress: ModelProgressHandler? = nil) {
        self.tier = tier
        self.progress = progress
    }

    /// The name people see in messages.
    public nonisolated var modelName: String {
        tier == .light ? "Parakeet v2 (English)" : "Parakeet v3 (multilingual)"
    }

    private nonisolated var version: AsrModelVersion {
        tier == .light ? .v2 : .v3
    }

    public func prepare() async throws {
        _ = try await loadedManager()
    }

    public func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        let manager = try await loadedManager()
        // Parakeet refuses audio shorter than one second. That much audio
        // holds a word at most, so it counts as silence.
        let minimum = ASRConstants.minimumRequiredSamples(
            forSampleRate: AudioChunk.transcriptionSampleRate
        )
        guard samples.count >= minimum else { return [] }

        // A fresh decoder state per chunk, so each chunk stands on its own.
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(samples, decoderState: &state)
        let words = buildWordTimings(from: result.tokenTimings ?? []).map {
            TimedWord(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
        if words.isEmpty && !result.text.isEmpty {
            return [TranscriptSegment(start: 0, end: result.duration, text: result.text)]
        }
        return TranscriptSegmentBuilder.segments(from: words)
    }

    /// The loaded model, loading it on the first call. Two streams asking at
    /// once share one load.
    private func loadedManager() async throws -> AsrManager {
        if let manager {
            return manager
        }
        if let lastFailure, Date().timeIntervalSince(lastFailure.date) < Self.retryDelay {
            throw lastFailure.error
        }
        let task =
            loading
            ?? Task { [version, progress, modelName] in
                try await Self.load(version: version, name: modelName, progress: progress)
            }
        loading = task
        do {
            let loaded = try await task.value
            manager = loaded
            loading = nil
            return loaded
        } catch {
            loading = nil
            let failure = TranscriptionError.modelUnavailable(
                model: modelName,
                reason: error.localizedDescription
            )
            lastFailure = (Date(), failure)
            throw failure
        }
    }

    private static func load(
        version: AsrModelVersion,
        name: String,
        progress: ModelProgressHandler?
    ) async throws -> AsrManager {
        let models = try await AsrModels.downloadAndLoad(
            version: version,
            progressHandler: fluidProgress(progress, model: name)
        )
        // The same settings bench/ measured, which are FluidAudio's batch settings.
        let config = ASRConfig(
            tdtConfig: TdtConfig(blankId: version.blankId),
            encoderHiddenSize: version.encoderHiddenSize
        )
        let manager = AsrManager(config: config)
        try await manager.loadModels(models)
        return manager
    }
}
