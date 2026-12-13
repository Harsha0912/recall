public enum UserSettingsError: Error, Equatable, CustomStringConvertible {
    case notJSON
    case notAnObject
    case unknownKeys([String], allowed: [String])
    case wrongType
    case intervalTooShort(Double)
    case outOfRange(key: String, value: String, allowed: String)
    case invalidHotKey(key: String, value: String)
    case notAnAbsolutePath(key: String, value: String)

    public var description: String {
        switch self {
        case .notJSON:
            return "It is not valid JSON."
        case .notAnObject:
            return "It must be a JSON object, like {\"excludedHosts\": [\"bank.com\"]}."
        case .unknownKeys(let keys, let allowed):
            return "Unknown keys: \(keys.joined(separator: ", ")). "
                + "Allowed: \(allowed.joined(separator: ", "))."
        case .wrongType:
            return
                "excludedBundleIDs, excludedHosts, alwaysBrowserBundleIDs and neverBrowserBundleIDs "
                + "must be lists of strings, "
                + "captureIntervalSeconds a number, transcriptionTier one of auto, light "
                + "or heavy, visualRecord and audio objects of numbers and true or false, "
                + "server an object with enabled (true or false), port (a number) and "
                + "allowedOrigins (a list of strings), hotKeys an object of strings, and digest "
                + "an object with enabled (true or false), hour (a number from 0 to 23) and "
                + "plainTextFolder (a path)."
        case .intervalTooShort(let seconds):
            return "captureIntervalSeconds is \(seconds); it must be at least "
                + "\(UserSettings.minimumCaptureInterval)."
        case .outOfRange(let key, let value, let allowed):
            return "\(key) is \(value); it must be from \(allowed)."
        case .notAnAbsolutePath(let key, let value):
            return "\(key) is \"\(value)\". Use a full path like \"/Volumes/Notes/Digests\" or "
                + "\"~/Digests\"."
        case .invalidHotKey(let key, let value):
            return "\(key) is \"\(value)\"; write it like \"ctrl+opt+cmd+R\" (one letter or "
                + "digit, at least one of ctrl, opt or cmd, and not the same as the other "
                + "hot key), or \"\" to turn it off."
        }
    }
}
