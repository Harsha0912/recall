import RecallCore

/// The one place that says which real engine and diarizer Recall runs.
///
/// Everything else talks to `TranscriptionEngine` and `Diarizer`, so moving
/// to another engine means changing this file and adding the new engine
/// next to it.
public enum SpeechModels {
    /// The speech-to-text engine for `tier`. Loads nothing until `prepare()`.
    public static func engine(
        for tier: HardwareTier,
        progress: ModelProgressHandler? = nil
    ) -> any TranscriptionEngine {
        ParakeetEngine(tier: tier, progress: progress)
    }

    /// A new diarizer with no voices known yet. Loads nothing until `prepare()`.
    public static func diarizer(progress: ModelProgressHandler? = nil) -> any Diarizer {
        FluidDiarizer(progress: progress)
    }
}
