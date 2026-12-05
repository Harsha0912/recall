public struct RetentionPolicy: Equatable, Sendable {
    public var videoDays: Int
    public var audioDays: Int
    public var textDays: Int?

    public init(videoDays: Int, audioDays: Int, textDays: Int? = nil) {
        self.videoDays = videoDays
        self.audioDays = audioDays
        self.textDays = textDays
    }

    public static func resolve(config: RecallConfig, hardware: HardwareTier) -> RetentionPolicy {
        let defaults = TierDefaults.forTier(config.transcriptionTier.resolved(for: hardware))
        return RetentionPolicy(
            videoDays: config.visualRecord.retentionDays ?? defaults.videoRetentionDays,
            audioDays: config.audio.retentionDays ?? defaults.audioRetentionDays
        )
    }
}

public struct VisualRecordPolicy: Equatable, Sendable {
    public var enabled: Bool
    public var resolutionScale: Double
    public var maxFramesPerSecond: Double

    public init(enabled: Bool, resolutionScale: Double, maxFramesPerSecond: Double) {
        self.enabled = enabled
        self.resolutionScale = resolutionScale
        self.maxFramesPerSecond = maxFramesPerSecond
    }

    public static func resolve(config: RecallConfig, hardware: HardwareTier) -> VisualRecordPolicy {
        let defaults = TierDefaults.forTier(config.transcriptionTier.resolved(for: hardware))
        let settings = config.visualRecord
        return VisualRecordPolicy(
            enabled: settings.enabled ?? true,
            resolutionScale: settings.resolutionScale ?? defaults.resolutionScale,
            maxFramesPerSecond: settings.maxFramesPerSecond ?? defaults.maxFramesPerSecond
        )
    }
}
