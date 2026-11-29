/// How long each kind of recording is kept, worked out from the settings
/// and the tier. Text is kept forever, because it is small and it is what
/// search reads.
public struct RetentionPolicy: Equatable, Sendable {
    public var videoDays: Int
    public var audioDays: Int
    /// Nil means forever.
    public var textDays: Int?

    public init(videoDays: Int, audioDays: Int, textDays: Int? = nil) {
        self.videoDays = videoDays
        self.audioDays = audioDays
        self.textDays = textDays
    }

    /// The user's `config.json` values where set, the tier defaults elsewhere.
    public static func resolve(config: RecallConfig, hardware: HardwareTier) -> RetentionPolicy {
        let defaults = TierDefaults.forTier(config.transcriptionTier.resolved(for: hardware))
        return RetentionPolicy(
            videoDays: config.visualRecord.retentionDays ?? defaults.videoRetentionDays,
            audioDays: config.audio.retentionDays ?? defaults.audioRetentionDays
        )
    }
}

/// What the visual record should do, worked out from the settings and the tier.
public struct VisualRecordPolicy: Equatable, Sendable {
    public var enabled: Bool
    public var resolutionScale: Double
    public var maxFramesPerSecond: Double

    public init(enabled: Bool, resolutionScale: Double, maxFramesPerSecond: Double) {
        self.enabled = enabled
        self.resolutionScale = resolutionScale
        self.maxFramesPerSecond = maxFramesPerSecond
    }

    /// On by default. `RecordingState.visualRecordEnabled` can still turn it
    /// off while Recall runs; this is the starting setting.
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
