public enum OCRFallbackPolicy: Equatable, Sendable {
    case on
    case offInSettings
    case offOnThisTier
    case offWithVisualRecord

    public static func resolve(config: RecallConfig, hardware: HardwareTier) -> OCRFallbackPolicy {
        let defaults = TierDefaults.forTier(config.transcriptionTier.resolved(for: hardware))
        guard config.visualRecord.enabled ?? true else { return .offWithVisualRecord }
        switch config.visualRecord.ocrFallback {
        case .some(true): return .on
        case .some(false): return .offInSettings
        case .none: return defaults.readsTextFromPixels ? .on : .offOnThisTier
        }
    }

    public var isOn: Bool { self == .on }

    public var text: String {
        switch self {
        case .on: "on"
        case .offInSettings: "off (visualRecord.ocrFallback is false in config.json)"
        case .offOnThisTier:
            "off on the light tier (set visualRecord.ocrFallback to true in config.json)"
        case .offWithVisualRecord: "off, because the visual record is off"
        }
    }
}
