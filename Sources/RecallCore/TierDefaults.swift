/// Every per-tier default in one place, so changing a number for the 8 GB
/// Air means changing one line here.
///
/// | Setting                     | light (8 GB Air) | heavy (64 GB M5 Max) |
/// | --------------------------- | ---------------- | -------------------- |
/// | visual record resolution    | 0.5              | 1.0                  |
/// | visual record frames/second | 0.5              | 1                    |
/// | video kept for              | 7 days           | 14 days              |
/// | audio kept for              | 30 days          | 30 days              |
/// | text (moments, transcripts) | forever          | forever              |
/// | offline speaker relabel     | off              | on                   |
///
/// DECISIONS.md explains where the numbers come from.
public struct TierDefaults: Equatable, Sendable {
    public var resolutionScale: Double
    public var maxFramesPerSecond: Double
    public var videoRetentionDays: Int
    public var audioRetentionDays: Int
    /// Whether finished stretches of audio get the offline diarizer's
    /// second, more accurate pass of speaker names. It peaked near 1.1 GB on
    /// a 10-minute stretch, so the 8 GB tier keeps the live names only.
    public var relabelsSpeakers: Bool

    public static let light = TierDefaults(
        resolutionScale: 0.5,
        maxFramesPerSecond: 0.5,
        videoRetentionDays: 7,
        audioRetentionDays: 30,
        relabelsSpeakers: false
    )

    public static let heavy = TierDefaults(
        resolutionScale: 1.0,
        maxFramesPerSecond: 1.0,
        videoRetentionDays: 14,
        audioRetentionDays: 30,
        relabelsSpeakers: true
    )

    public static func forTier(_ tier: HardwareTier) -> TierDefaults {
        switch tier {
        case .light: .light
        case .heavy: .heavy
        }
    }
}

extension TranscriptionTier {
    /// The tier to run: an explicit `light` or `heavy` wins, and `auto`
    /// follows the hardware. The visual record uses the same tier, so one
    /// setting makes the whole app lighter.
    public func resolved(for hardware: HardwareTier) -> HardwareTier {
        switch self {
        case .auto: hardware
        case .light: .light
        case .heavy: .heavy
        }
    }
}
