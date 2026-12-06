import RecallCore

public func chooseEngineTier(setting: TranscriptionTier, hardware: HardwareTier) -> HardwareTier {
    setting.resolved(for: hardware)
}
