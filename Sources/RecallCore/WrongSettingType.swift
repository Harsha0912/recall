extension UserSettingsError {
    static func wrongType(at path: [any CodingKey]) -> UserSettingsError {
        let names = path.filter { $0.intValue == nil }.map(\.stringValue)
        guard let first = names.first, let top = UserSettings.CodingKeys(stringValue: first) else {
            return .wrongType(key: "Every setting", needed: "the kind of value it expects")
        }
        guard names.count > 1, let needed = top.needed(inside: names[1]) else {
            return .wrongType(key: first, needed: top.needed)
        }
        return .wrongType(key: "\(first).\(names[1])", needed: needed)
    }
}

extension DecodingError {
    var codingPath: [any CodingKey] {
        switch self {
        case .typeMismatch(_, let context), .valueNotFound(_, let context),
            .dataCorrupted(let context):
            context.codingPath
        case .keyNotFound(let key, let context): context.codingPath + [key]
        @unknown default: []
        }
    }
}

extension UserSettings.CodingKeys {
    private static let apps = "a list of app IDs in quotes, such as [\"com.example.app\"]"
    private static let sites = "a list of sites in quotes, such as [\"example.com\"]"

    var needed: String {
        switch self {
        case .excludedBundleIDs, .alwaysBrowserBundleIDs, .neverBrowserBundleIDs,
            .claudeHiddenBundleIDs:
            Self.apps
        case .excludedHosts, .claudeHiddenHosts: Self.sites
        case .aiHiddenIntervals:
            "a list of timed hides, each with a bundleID in quotes, a start and a later end, both as numbers"
        case .recordPrivateWindows, .recordUnverifiedBrowserAudio: "true or false"
        case .captureIntervalSeconds: "a number"
        case .transcriptionTier: "\"auto\", \"light\" or \"heavy\""
        case .visualRecord, .audio, .storage, .server, .hotKeys:
            "a group of settings inside { and }"
        }
    }

    func needed(inside name: String) -> String? {
        switch self {
        case .visualRecord:
            switch VisualRecordSettings.CodingKeys(stringValue: name) {
            case .enabled: "true or false"
            case .resolutionScale, .maxFramesPerSecond: "a number"
            case .retentionDays: "a whole number"
            case nil: nil
            }
        case .audio:
            switch AudioSettings.CodingKeys(stringValue: name) {
            case .retentionDays: "a whole number"
            case .multilingual: "true or false"
            case nil: nil
            }
        case .storage:
            switch StorageSettings.CodingKeys(stringValue: name) {
            case .budgetGB: "a number"
            case .deleteOldTextWhenFull: "true or false"
            case .textRetentionDays: "a whole number"
            case nil: nil
            }
        case .server:
            switch ServerSettings.CodingKeys(stringValue: name) {
            case .enabled: "true or false"
            case .port: "a whole number"
            case .allowedOrigins: "a list of addresses in quotes"
            case nil: nil
            }
        case .hotKeys:
            "keys in quotes: ctrl, opt or cmd, then a letter, a digit or Space, joined with +"
        default: nil
        }
    }
}
