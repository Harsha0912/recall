import RecallCore

/// The one place that says which real engine and diarizer Recall runs.
///
/// Everything else talks to `TranscriptionEngine` and `Diarizer`, so moving
/// to another engine means changing this file and adding the new engine
/// next to it.
public enum SpeechModels {
    /// The speech-to-text engine for `tier`. Loads nothing until `prepare()`.
    ///
    /// Both tiers run Parakeet v2 (English), the best engine on chunked audio
    /// in bench/. `multilingual` swaps in Parakeet v3 for other languages.
    public static func engine(
        for tier: HardwareTier,
        multilingual: Bool = false,
        progress: ModelProgressHandler? = nil
    ) -> any TranscriptionEngine {
        ParakeetEngine(
            tier: tier,
            model: multilingual ? .multilingual : .english,
            progress: progress
        )
    }

    /// A new live diarizer with no voices known yet. It remembers voices
    /// between chunks. Loads nothing until `prepare()`.
    public static func liveDiarizer(progress: ModelProgressHandler? = nil) -> any Diarizer {
        FluidDiarizer(progress: progress)
    }

    /// A diarizer for a whole file or a finished stretch. It groups every
    /// voice in the audio at once, which labels speakers better than the live
    /// one but needs all the audio up front.
    public static func offlineDiarizer(
        progress: ModelProgressHandler? = nil
    ) -> any Diarizer {
        FluidOfflineDiarizer(progress: progress)
    }
}
