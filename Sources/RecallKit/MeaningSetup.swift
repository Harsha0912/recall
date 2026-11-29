import Foundation
import RecallCore
import RecallEmbeddings

/// Which embedding model this data folder uses, and where it lives.
///
/// The tier comes from `config.json` (`transcriptionTier`) and the Mac's
/// memory, the same as every other per-tier choice, so the CLI and the app
/// always pick the same model.
public struct MeaningSetup: Sendable {
    public var tier: HardwareTier
    public var folder: ModelFolder

    public init(tier: HardwareTier, folder: ModelFolder = .standard()) {
        self.tier = tier
        self.folder = folder
    }

    /// The setup for a data folder, reading its `config.json`.
    public static func load(dataDirectory: URL) throws -> MeaningSetup {
        let config = try ConfigFile.load(dataDirectory: dataDirectory)
        return MeaningSetup(tier: config.transcriptionTier.resolved(for: HardwareTier.current()))
    }

    public var model: EmbeddingModel { EmbeddingModel.forTier(tier) }

    /// The engine, downloading the model when first prepared.
    public func engine() -> (any EmbeddingEngine)? {
        EmbeddingEngines.engine(for: tier, folder: folder)
    }

    /// The engine only if the model is already downloaded.
    public func installedEngine() -> (any EmbeddingEngine)? {
        EmbeddingEngines.installedEngine(for: tier, folder: folder)
    }

    public var unavailableReason: String {
        EmbeddingEngines.unavailableReason(for: tier, folder: folder)
    }
}
