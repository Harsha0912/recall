import RecallCore

public enum SpeechModels {
    public static func engine(
        for tier: HardwareTier,
        multilingual: Bool = false,
        repairsAtOnce: Bool = false,
        progress: ModelProgressHandler? = nil
    ) -> any TranscriptionEngine {
        ParakeetEngine(
            tier: tier,
            model: multilingual ? .multilingual : .english,
            repairsAtOnce: repairsAtOnce,
            progress: progress
        )
    }

    public static func liveDiarizer(progress: ModelProgressHandler? = nil) -> any Diarizer {
        FluidDiarizer(progress: progress)
    }

    public static func offlineDiarizer(
        progress: ModelProgressHandler? = nil
    ) -> any Diarizer {
        FluidOfflineDiarizer(progress: progress)
    }
}
