import RecallCore

/// Picks which transcription engine to run.
///
/// An explicit `light` or `heavy` setting always wins. `auto` follows the
/// hardware, so an 8 GB Mac gets the light engine without anyone setting it.
public func chooseEngineTier(setting: TranscriptionTier, hardware: HardwareTier) -> HardwareTier {
    switch setting {
    case .auto:
        return hardware
    case .light:
        return .light
    case .heavy:
        return .heavy
    }
}
