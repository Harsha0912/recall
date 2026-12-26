public struct TierDefaults: Equatable, Sendable {
    public var resolutionScale: Double
    public var maxFramesPerSecond: Double
    public var videoRetentionDays: Int
    public var audioRetentionDays: Int
    public var relabelsSpeakers: Bool
    public var storageBudgetGB: Double

    public static let light = TierDefaults(
        resolutionScale: 0.5,
        maxFramesPerSecond: 0.5,
        videoRetentionDays: 7,
        audioRetentionDays: 30,
        relabelsSpeakers: false,
        storageBudgetGB: 20
    )

    public static let heavy = TierDefaults(
        resolutionScale: 0.5,
        maxFramesPerSecond: 1.0,
        videoRetentionDays: 14,
        audioRetentionDays: 30,
        relabelsSpeakers: true,
        storageBudgetGB: 50
    )

    static let longestVideoDays = max(light.videoRetentionDays, heavy.videoRetentionDays)

    public static func forTier(_ tier: HardwareTier) -> TierDefaults {
        switch tier {
        case .light: .light
        case .heavy: .heavy
        }
    }
}

extension TranscriptionTier {
    public func resolved(for hardware: HardwareTier) -> HardwareTier {
        switch self {
        case .auto: hardware
        case .light: .light
        case .heavy: .heavy
        }
    }
}
