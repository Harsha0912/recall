import Foundation

/// What a person can change in `<data folder>/config.json`.
///
/// Every field is optional in the file. Apps and hosts listed here are added
/// on top of the defaults; they never remove a default. A file looks like:
///
///     {
///       "excludedBundleIDs": ["com.example.MyBankApp"],
///       "excludedHosts": ["mycreditunion.org"],
///       "captureIntervalSeconds": 5
///     }
public struct UserSettings: Equatable, Codable, Sendable {
    /// The file name inside the data folder.
    public static let fileName = "config.json"

    /// The shortest capture interval we accept, the same as `recall capture`.
    public static let minimumCaptureInterval: Double = 0.5

    public var excludedBundleIDs: [String]
    public var excludedHosts: [String]
    public var captureIntervalSeconds: Double?

    public init(
        excludedBundleIDs: [String] = [],
        excludedHosts: [String] = [],
        captureIntervalSeconds: Double? = nil
    ) {
        self.excludedBundleIDs = excludedBundleIDs
        self.excludedHosts = excludedHosts
        self.captureIntervalSeconds = captureIntervalSeconds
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
    }

    /// Reads settings from the bytes of a `config.json` file.
    ///
    /// A misspelled key is an error instead of being ignored. Otherwise a
    /// typo like `excludedHost` would silently leave your bank unblocked.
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
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        let unknown = fields.keys.filter { !known.contains($0) }.sorted()
        guard unknown.isEmpty else {
            throw UserSettingsError.unknownKeys(unknown)
        }
        do {
            return try JSONDecoder().decode(UserSettings.self, from: data)
        } catch {
            throw UserSettingsError.wrongType
        }
    }

    /// `config` with these settings added on top.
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
        return result
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case excludedBundleIDs
        case excludedHosts
        case captureIntervalSeconds
    }
}

/// Why `config.json` could not be used. Recall stops instead of falling back
/// to the defaults, because a broken file may hold exclusions you rely on.
public enum UserSettingsError: Error, Equatable, CustomStringConvertible {
    case notJSON
    case notAnObject
    case unknownKeys([String])
    case wrongType
    case intervalTooShort(Double)

    public var description: String {
        switch self {
        case .notJSON:
            return "It is not valid JSON."
        case .notAnObject:
            return "It must be a JSON object, like {\"excludedHosts\": [\"bank.com\"]}."
        case .unknownKeys(let keys):
            let allowed = UserSettings.CodingKeys.allCases.map(\.rawValue).joined(separator: ", ")
            return "Unknown keys: \(keys.joined(separator: ", ")). Allowed: \(allowed)."
        case .wrongType:
            return "excludedBundleIDs and excludedHosts must be lists of strings, "
                + "and captureIntervalSeconds a number."
        case .intervalTooShort(let seconds):
            return "captureIntervalSeconds is \(seconds); it must be at least "
                + "\(UserSettings.minimumCaptureInterval)."
        }
    }
}
