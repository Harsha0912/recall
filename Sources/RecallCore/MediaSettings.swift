public struct VisualRecordSettings: Equatable, Codable, Sendable {
    public var enabled: Bool?
    public var resolutionScale: Double?
    public var maxFramesPerSecond: Double?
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

public struct AudioSettings: Equatable, Codable, Sendable {
    public var retentionDays: Int?
    public var multilingual: Bool?

    public init(retentionDays: Int? = nil, multilingual: Bool? = nil) {
        self.retentionDays = retentionDays
        self.multilingual = multilingual
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case retentionDays, multilingual
    }
}

public struct StorageSettings: Equatable, Codable, Sendable {
    public var budgetGB: Double?
    public var deleteOldTextWhenFull: Bool?
    public var textRetentionDays: Int?

    public init(
        budgetGB: Double? = nil,
        deleteOldTextWhenFull: Bool? = nil,
        textRetentionDays: Int? = nil
    ) {
        self.budgetGB = budgetGB
        self.deleteOldTextWhenFull = deleteOldTextWhenFull
        self.textRetentionDays = textRetentionDays
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case budgetGB, deleteOldTextWhenFull, textRetentionDays
    }
}

public enum SettingLimits {
    public static let resolutionScale: ClosedRange<Double> = 0.1...1.0
    public static let maxFramesPerSecond: ClosedRange<Double> = 0.1...5.0
    public static let retentionDays: ClosedRange<Int> = 1...3_650
    public static let storageBudgetGB: ClosedRange<Double> = 1...100_000
}
