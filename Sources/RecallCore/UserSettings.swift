import Foundation

public struct UserSettings: Equatable, Codable, Sendable {
    public static let fileName = "config.json"

    public static let minimumCaptureInterval: Double = 0.5

    public var excludedBundleIDs: [String]
    public var excludedHosts: [String]
    public var recordPrivateWindows: Bool?
    public var recordUnverifiedBrowserAudio: Bool?
    public var captureIntervalSeconds: Double?
    public var transcriptionTier: TranscriptionTier?
    public var visualRecord: VisualRecordSettings?
    public var audio: AudioSettings?
    public var storage: StorageSettings?
    public var server: ServerSettings?
    public var alwaysBrowserBundleIDs: [String]
    public var neverBrowserBundleIDs: [String]
    public var mcpScreenExcerpt: Bool?
    public var claudeHiddenBundleIDs: [String] = []
    public var aiHiddenIntervals: [AppHideInterval] = []
    public var claudeHiddenHosts: [String] = []

    public var hotKeys: HotKeySettings?

    public init(
        excludedBundleIDs: [String] = [],
        excludedHosts: [String] = [],
        captureIntervalSeconds: Double? = nil,
        transcriptionTier: TranscriptionTier? = nil,
        visualRecord: VisualRecordSettings? = nil,
        audio: AudioSettings? = nil,
        storage: StorageSettings? = nil,
        server: ServerSettings? = nil,
        alwaysBrowserBundleIDs: [String] = [],
        neverBrowserBundleIDs: [String] = [],
        hotKeys: HotKeySettings? = nil
    ) {
        self.excludedBundleIDs = excludedBundleIDs
        self.excludedHosts = excludedHosts
        self.captureIntervalSeconds = captureIntervalSeconds
        self.transcriptionTier = transcriptionTier
        self.visualRecord = visualRecord
        self.audio = audio
        self.storage = storage
        self.server = server
        self.alwaysBrowserBundleIDs = alwaysBrowserBundleIDs
        self.neverBrowserBundleIDs = neverBrowserBundleIDs
        self.hotKeys = hotKeys
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        excludedBundleIDs =
            try container.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? []
        excludedHosts = try container.decodeIfPresent([String].self, forKey: .excludedHosts) ?? []
        recordPrivateWindows = try container.decodeIfPresent(
            Bool.self,
            forKey: .recordPrivateWindows
        )
        recordUnverifiedBrowserAudio = try container.decodeIfPresent(
            Bool.self,
            forKey: .recordUnverifiedBrowserAudio
        )
        captureIntervalSeconds = try container.decodeIfPresent(
            Double.self,
            forKey: .captureIntervalSeconds
        )
        transcriptionTier = try container.decodeIfPresent(
            TranscriptionTier.self,
            forKey: .transcriptionTier
        )
        visualRecord = try container.decodeIfPresent(
            VisualRecordSettings.self,
            forKey: .visualRecord
        )
        audio = try container.decodeIfPresent(AudioSettings.self, forKey: .audio)
        storage = try container.decodeIfPresent(StorageSettings.self, forKey: .storage)
        server = try container.decodeIfPresent(ServerSettings.self, forKey: .server)
        alwaysBrowserBundleIDs =
            try container.decodeIfPresent([String].self, forKey: .alwaysBrowserBundleIDs) ?? []
        neverBrowserBundleIDs =
            try container.decodeIfPresent([String].self, forKey: .neverBrowserBundleIDs) ?? []
        mcpScreenExcerpt = try container.decodeIfPresent(Bool.self, forKey: .mcpScreenExcerpt)
        claudeHiddenBundleIDs =
            try container.decodeIfPresent([String].self, forKey: .claudeHiddenBundleIDs) ?? []
        aiHiddenIntervals =
            try container.decodeIfPresent([AppHideInterval].self, forKey: .aiHiddenIntervals) ?? []
        guard aiHiddenIntervals.allSatisfy({ !$0.bundleID.isEmpty && $0.start < $0.end }) else {
            throw UserSettingsError.wrongType(at: [CodingKeys.aiHiddenIntervals.rawValue])
        }
        claudeHiddenHosts =
            try container.decodeIfPresent([String].self, forKey: .claudeHiddenHosts) ?? []
        hotKeys = try container.decodeIfPresent(HotKeySettings.self, forKey: .hotKeys)
    }

    public static func decode(from data: Data) throws -> UserSettings {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw UserSettingsError.notJSON
        }
        guard let fields = object as? [String: Any] else {
            throw UserSettingsError.notAnObject
        }
        try checkKeys(
            fields,
            allowed: CodingKeys.allCases.map(\.rawValue) + ["claudeScreenText"],
            prefix: ""
        )
        if let visual = fields[CodingKeys.visualRecord.rawValue] as? [String: Any] {
            let allowed = VisualRecordSettings.CodingKeys.allCases.map(\.rawValue)
            try checkKeys(visual, allowed: allowed, prefix: "visualRecord.")
        }
        if let audio = fields[CodingKeys.audio.rawValue] as? [String: Any] {
            let allowed = AudioSettings.CodingKeys.allCases.map(\.rawValue)
            try checkKeys(audio, allowed: allowed, prefix: "audio.")
        }
        if let storage = fields[CodingKeys.storage.rawValue] as? [String: Any] {
            let allowed = StorageSettings.CodingKeys.allCases.map(\.rawValue)
            try checkKeys(storage, allowed: allowed, prefix: "storage.")
        }
        if let server = fields[CodingKeys.server.rawValue] as? [String: Any] {
            let allowed = ServerSettings.CodingKeys.allCases.map(\.rawValue)
            try checkKeys(server, allowed: allowed, prefix: "server.")
        }
        if let hotKeys = fields[CodingKeys.hotKeys.rawValue] as? [String: Any] {
            let allowed = HotKeySettings.CodingKeys.allCases.map(\.rawValue)
            try checkKeys(hotKeys, allowed: allowed, prefix: "hotKeys.")
        }
        do {
            return try JSONDecoder().decode(UserSettings.self, from: data)
        } catch let error as UserSettingsError {
            throw error
        } catch {
            throw UserSettingsError.wrongType(at: wrongSetting(in: fields))
        }
    }

    private static func wrongSetting(in fields: [String: Any]) -> [String] {
        func isWrong(_ part: [String: Any]) -> Bool {
            guard JSONSerialization.isValidJSONObject(part),
                let data = try? JSONSerialization.data(withJSONObject: part)
            else { return true }
            return (try? JSONDecoder().decode(UserSettings.self, from: data)) == nil
        }
        for key in CodingKeys.allCases.map(\.rawValue) {
            guard let value = fields[key], isWrong([key: value]) else { continue }
            let group = value as? [String: Any] ?? [:]
            let name = group.keys.sorted().first { isWrong([key: [$0: group[$0] as Any]]) }
            return [key] + [name].compactMap { $0 }
        }
        return []
    }

    private static func checkKeys(_ fields: [String: Any], allowed: [String], prefix: String)
        throws
    {
        let unknown = fields.keys.filter { !allowed.contains($0) }.sorted()
        guard unknown.isEmpty else {
            throw UserSettingsError.unknownKeys(
                unknown.map { prefix + $0 },
                allowed: allowed.map { prefix + $0 }
            )
        }
    }

    public func applied(to config: RecallConfig) throws -> RecallConfig {
        var result = config
        result.alwaysBrowserBundleIDs = alwaysBrowserBundleIDs
        result.neverBrowserBundleIDs = neverBrowserBundleIDs
        result.exclusions.bundleIDs.formUnion(excludedBundleIDs)
        result.exclusions.hosts.append(contentsOf: excludedHosts)
        result.claudeHidden = ShareFilter(
            bundleIDs: claudeHiddenBundleIDs,
            hosts: claudeHiddenHosts,
            intervals: aiHiddenIntervals
        )
        if let recordPrivateWindows {
            result.exclusions.recordsPrivateWindows = recordPrivateWindows
        }
        if let recordUnverifiedBrowserAudio {
            result.exclusions.recordsUnverifiedBrowserAudio = recordUnverifiedBrowserAudio
        }
        if let interval = captureIntervalSeconds {
            guard interval.isFinite, interval >= Self.minimumCaptureInterval else {
                throw UserSettingsError.intervalTooShort(interval)
            }
            result.captureInterval = interval
        }
        if let transcriptionTier {
            result.transcriptionTier = transcriptionTier
        }
        if let visualRecord {
            try Self.check(visualRecord)
            result.visualRecord = visualRecord
        }
        if let audio {
            try Self.check(
                audio.retentionDays,
                in: SettingLimits.retentionDays,
                "audio.retentionDays"
            )
            result.audio = audio
        }
        if let storage {
            try Self.check(storage.budgetGB, in: SettingLimits.storageBudgetGB, "storage.budgetGB")
            try Self.check(
                storage.textRetentionDays,
                in: SettingLimits.retentionDays,
                "storage.textRetentionDays"
            )
            result.storage = storage
        }
        if let server {
            try Self.check(server.port, in: ServerSettings.portRange, "server.port")
            result.server = server
        }
        if let hotKeys {
            try hotKeys.check()
            result.hotKeys = hotKeys
        }
        return result
    }

    private static func check(_ visual: VisualRecordSettings) throws {
        try check(
            visual.resolutionScale,
            in: SettingLimits.resolutionScale,
            "visualRecord.resolutionScale"
        )
        try check(
            visual.maxFramesPerSecond,
            in: SettingLimits.maxFramesPerSecond,
            "visualRecord.maxFramesPerSecond"
        )
        try check(
            visual.retentionDays,
            in: SettingLimits.retentionDays,
            "visualRecord.retentionDays"
        )
    }

    private static func check<Number: Comparable & CustomStringConvertible>(
        _ value: Number?,
        in range: ClosedRange<Number>,
        _ key: String
    ) throws {
        if let value, !range.contains(value) {
            throw UserSettingsError.outOfRange(
                key: key,
                value: value.description,
                allowed: "\(range.lowerBound) to \(range.upperBound)"
            )
        }
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case excludedBundleIDs
        case excludedHosts
        case recordPrivateWindows
        case recordUnverifiedBrowserAudio
        case captureIntervalSeconds
        case transcriptionTier
        case visualRecord
        case audio
        case storage
        case server
        case hotKeys
        case alwaysBrowserBundleIDs
        case neverBrowserBundleIDs
        case mcpScreenExcerpt
        case claudeHiddenBundleIDs
        case aiHiddenIntervals
        case claudeHiddenHosts
    }
}
