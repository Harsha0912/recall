import Foundation

/// What a person can change in `<data folder>/config.json`.
///
/// Every field is optional in the file. Apps and hosts listed here are added
/// on top of the defaults; they never remove a default. A file looks like:
///
///     {
///       "excludedBundleIDs": ["com.example.MyBankApp"],
///       "excludedHosts": ["mycreditunion.org"],
///       "captureIntervalSeconds": 5,
///       "transcriptionTier": "light",
///       "visualRecord": {"enabled": true, "retentionDays": 7},
///       "audio": {"retentionDays": 30, "multilingual": false},
///       "server": {"enabled": true, "port": 3939},
///       "hotKeys": {"pause": "ctrl+opt+cmd+R"}
///     }
public struct UserSettings: Equatable, Codable, Sendable {
    /// The file name inside the data folder.
    public static let fileName = "config.json"

    /// The shortest capture interval we accept, the same as `recall capture`.
    public static let minimumCaptureInterval: Double = 0.5

    public var excludedBundleIDs: [String]
    public var excludedHosts: [String]
    public var captureIntervalSeconds: Double?
    public var transcriptionTier: TranscriptionTier?
    public var visualRecord: VisualRecordSettings?
    public var audio: AudioSettings?
    public var server: ServerSettings?
    public var hotKeys: HotKeySettings?

    public init(
        excludedBundleIDs: [String] = [],
        excludedHosts: [String] = [],
        captureIntervalSeconds: Double? = nil,
        transcriptionTier: TranscriptionTier? = nil,
        visualRecord: VisualRecordSettings? = nil,
        audio: AudioSettings? = nil,
        server: ServerSettings? = nil,
        hotKeys: HotKeySettings? = nil
    ) {
        self.excludedBundleIDs = excludedBundleIDs
        self.excludedHosts = excludedHosts
        self.captureIntervalSeconds = captureIntervalSeconds
        self.transcriptionTier = transcriptionTier
        self.visualRecord = visualRecord
        self.audio = audio
        self.server = server
        self.hotKeys = hotKeys
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        excludedBundleIDs =
            try container.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? []
        excludedHosts = try container.decodeIfPresent([String].self, forKey: .excludedHosts) ?? []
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
        server = try container.decodeIfPresent(ServerSettings.self, forKey: .server)
        hotKeys = try container.decodeIfPresent(HotKeySettings.self, forKey: .hotKeys)
    }

    /// Reads settings from the bytes of a `config.json` file.
    ///
    /// A misspelled key is an error instead of being ignored, at the top
    /// level and inside `visualRecord`, `audio`, `server` and `hotKeys`.
    /// Otherwise a typo like `excludedHost` would silently leave your bank
    /// unblocked.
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
        try checkKeys(fields, allowed: CodingKeys.allCases.map(\.rawValue), prefix: "")
        if let visual = fields[CodingKeys.visualRecord.rawValue] as? [String: Any] {
            let allowed = VisualRecordSettings.CodingKeys.allCases.map(\.rawValue)
            try checkKeys(visual, allowed: allowed, prefix: "visualRecord.")
        }
        if let audio = fields[CodingKeys.audio.rawValue] as? [String: Any] {
            let allowed = AudioSettings.CodingKeys.allCases.map(\.rawValue)
            try checkKeys(audio, allowed: allowed, prefix: "audio.")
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
        } catch {
            throw UserSettingsError.wrongType
        }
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

    /// `config` with these settings added on top. Throws when a number is
    /// outside the range in `SettingLimits`.
    public func applied(to config: RecallConfig) throws -> RecallConfig {
        var result = config
        result.exclusions.bundleIDs.formUnion(excludedBundleIDs)
        result.exclusions.hosts.append(contentsOf: excludedHosts)
        if let interval = captureIntervalSeconds {
            guard interval >= Self.minimumCaptureInterval else {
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
        case captureIntervalSeconds
        case transcriptionTier
        case visualRecord
        case audio
        case server
        case hotKeys
    }
}
