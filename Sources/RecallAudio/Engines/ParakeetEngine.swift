import FluidAudio
import Foundation
import RecallCore

public actor ParakeetEngine: TranscriptionEngine {
    public static let retryDelay: TimeInterval = 60
    package static let minimumSamples = ASRConstants.minimumRequiredSamples(
        forSampleRate: AudioChunk.transcriptionSampleRate
    )

    public enum Model: Sendable {
        case english
        case multilingual

        var name: String {
            self == .english ? "Parakeet v2 (English)" : "Parakeet v3 (multilingual)"
        }

        var version: AsrModelVersion { self == .english ? .v2 : .v3 }

        var repository: Repo { self == .english ? .parakeetV2 : .parakeetV3 }

        var parts: Set<String> {
            let models =
                self == .english
                ? ModelNames.ASR.requiredModels : ModelNames.ASR.requiredModelsV3()
            return models.union([ModelNames.ASR.vocabularyFile])
        }
    }

    public nonisolated let tier: HardwareTier
    public nonisolated let model: Model
    private let holder: ModelHolder<AsrManager>

    public init(
        tier: HardwareTier,
        model: Model = .english,
        repairsAtOnce: Bool = false,
        progress: ModelProgressHandler? = nil
    ) {
        self.tier = tier
        self.model = model
        holder = ModelHolder(
            name: model.name,
            files: Self.files(
                of: model,
                in: AsrModels.defaultCacheDirectory(for: model.version),
                progress: progress
            ),
            repairs: repairsAtOnce ? .atOnce : .afterThreeFailures,
            retryDelay: .seconds(Self.retryDelay)
        )
    }

    public nonisolated var modelName: String { model.name }

    public func prepare() async throws {
        _ = try await holder.loaded()
    }

    public func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        let manager = try await holder.loaded()
        guard samples.count >= Self.minimumSamples else { return [] }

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

    static func files(
        of model: Model,
        in folder: URL,
        progress: ModelProgressHandler? = nil,
        fetch: (@Sendable (URL) async throws -> Void)? = nil
    ) -> ModelHolder<AsrManager>.Files {
        let version = model.version
        let isWhole: @Sendable (URL) -> Bool = { AsrModels.modelsExist(at: $0, version: version) }
        let download =
            fetch ?? { folder in
                try await ModelHub.download(
                    model.repository,
                    to: folder.deletingLastPathComponent(),
                    progressHandler: downloadProgress(progress, model: model.name)
                )
            }
        let repair = ModelRepair(
            folder: folder,
            parts: model.parts,
            isWhole: isWhole,
            download: download,
            check: { _ = try AsrModels.loadLocal(from: $0, version: version) }
        )
        return ModelHolder<AsrManager>.Files(
            areHere: { isWhole(folder) },
            download: { try await download(folder) },
            load: { try await load(version, from: folder) },
            repair: { try await repair.run() },
            tidy: { repair.tidy() }
        )
    }

    private static func load(_ version: AsrModelVersion, from folder: URL) async throws
        -> AsrManager
    {
        let models = try AsrModels.loadLocal(from: folder, version: version)
        let config = ASRConfig(
            tdtConfig: TdtConfig(blankId: version.blankId),
            encoderHiddenSize: version.encoderHiddenSize
        )
        let manager = AsrManager(config: config)
        try await manager.loadModels(models)
        return manager
    }
}
