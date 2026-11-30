import RecallCore

/// Picks the real engine for a tier.
///
/// The app's indexer and `recall index run` use `engine(for:folder:)`, which
/// downloads the model on first use. `recall search` uses
/// `installedEngine(for:folder:)`, which never downloads, so a search is
/// never slowed by a 134 MB download.
public enum EmbeddingEngines {
    public static var isSupported: Bool {
        guard #available(macOS 15.0, *) else { return false }
        return true
    }

    /// The tier's engine, downloading its model when first prepared. Nil on
    /// macOS 14, where the library's `MLTensor` does not exist.
    public static func engine(for tier: HardwareTier, folder: ModelFolder) -> (any EmbeddingEngine)?
    {
        guard #available(macOS 15.0, *) else { return nil }
        return HuggingFaceEmbeddingEngine(model: EmbeddingModel.forTier(tier), folder: folder)
    }

    /// The tier's engine only when its model is already on disk.
    public static func installedEngine(
        for tier: HardwareTier,
        folder: ModelFolder
    ) -> (any EmbeddingEngine)? {
        guard folder.isDownloaded(EmbeddingModel.forTier(tier)) else { return nil }
        return engine(for: tier, folder: folder)
    }

    /// One line on why there is no engine, for `recall search` and
    /// `recall index status`.
    public static func unavailableReason(for tier: HardwareTier, folder: ModelFolder) -> String {
        guard #available(macOS 15.0, *) else {
            return "Meaning search needs macOS 15 or newer."
        }
        let model = EmbeddingModel.forTier(tier)
        if !folder.isDownloaded(model) {
            return "The \(model.repository) model is not downloaded yet. "
                + "Keep Recall.app running or run `recall index run`."
        }
        return "Meaning search is available."
    }
}
