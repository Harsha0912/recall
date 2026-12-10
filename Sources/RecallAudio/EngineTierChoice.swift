import RecallCore

/// Picks which transcription engine to run.
///
/// An explicit `light` or `heavy` setting always wins. `auto` follows the
/// hardware, so an 8 GB Mac gets the light engine without anyone setting it.
/// The rule itself lives in `TranscriptionTier.resolved(for:)` so the visual
/// record can use it too.
public func chooseEngineTier(setting: TranscriptionTier, hardware: HardwareTier) -> HardwareTier {
    setting.resolved(for: hardware)
}
