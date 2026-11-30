import RecallCore

public enum EmbeddingEngines {
    public static var isSupported: Bool {
        guard #available(macOS 15.0, *) else { return false }
        return true
    }

    public static func engine(for tier: HardwareTier, folder: ModelFolder) -> (any EmbeddingEngine)?
    {
        guard #available(macOS 15.0, *) else { return nil }
        return HuggingFaceEmbeddingEngine(model: EmbeddingModel.forTier(tier), folder: folder)
    }

    public static func installedEngine(
        for tier: HardwareTier,
        folder: ModelFolder
    ) -> (any EmbeddingEngine)? {
        guard folder.isDownloaded(EmbeddingModel.forTier(tier)) else { return nil }
        return engine(for: tier, folder: folder)
    }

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
