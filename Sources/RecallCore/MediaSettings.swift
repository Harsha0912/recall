/// The `visualRecord` part of `config.json`. Every field is optional; a
/// missing one takes the tier default from `TierDefaults`.
///
///     "visualRecord": {"enabled": true, "resolutionScale": 0.5,
///                      "maxFramesPerSecond": 0.5, "retentionDays": 7}
public struct VisualRecordSettings: Equatable, Codable, Sendable {
    /// Off means text only: no screen pixels are recorded.
    public var enabled: Bool?
    /// 1.0 is the display's own resolution, 0.5 is half the width and height.
    public var resolutionScale: Double?
    /// The most frames kept per second. Unchanged frames are never kept.
    public var maxFramesPerSecond: Double?
    /// Video older than this many days is deleted.
    public var retentionDays: Int?

    public init(
        enabled: Bool? = nil,
        resolutionScale: Double? = nil,
        maxFramesPerSecond: Double? = nil,
        retentionDays: Int? = nil
    ) {
        self.enabled = enabled
        self.resolutionScale = resolutionScale
        self.maxFramesPerSecond = maxFramesPerSecond
        self.retentionDays = retentionDays
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, resolutionScale, maxFramesPerSecond, retentionDays
    }
}

/// The `audio` part of `config.json`.
///
///     "audio": {"retentionDays": 30, "multilingual": false}
public struct AudioSettings: Equatable, Codable, Sendable {
    /// Audio files older than this many days are deleted. Their transcripts stay.
    public var retentionDays: Int?
    /// True runs Parakeet v3, which knows 25 European languages, instead of
    /// the English-only v2. v2 scored better on English in bench/, so off
    /// is the default.
    public var multilingual: Bool?

    public init(retentionDays: Int? = nil, multilingual: Bool? = nil) {
        self.retentionDays = retentionDays
        self.multilingual = multilingual
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case retentionDays, multilingual
    }
}

/// The ranges a setting must fall in. `applied(to:)` checks them, so a typo
/// like a scale of 50 is an error instead of a full disk.
public enum SettingLimits {
    public static let resolutionScale: ClosedRange<Double> = 0.1...1.0
    public static let maxFramesPerSecond: ClosedRange<Double> = 0.1...5.0
    public static let retentionDays: ClosedRange<Int> = 1...3_650
}
