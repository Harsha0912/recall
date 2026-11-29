/// The `hotKeys` part of `config.json`: shortcuts that work in any app.
///
///     "hotKeys": {"pause": "ctrl+opt+cmd+R", "callMode": "ctrl+opt+cmd+C"}
///
/// A missing key takes the default below. An empty string turns that
/// shortcut off.
public struct HotKeySettings: Equatable, Codable, Sendable {
    /// Control-Option-Command-R. Few apps use all three modifiers at once,
    /// so it is unlikely to clash with a shortcut you already have.
    public static let defaultPause = "ctrl+opt+cmd+R"
    public static let defaultCallMode = "ctrl+opt+cmd+C"

    /// Pauses recording, or resumes it when paused.
    public var pause: String?
    /// Turns call mode on or off.
    public var callMode: String?

    public init(pause: String? = nil, callMode: String? = nil) {
        self.pause = pause
        self.callMode = callMode
    }

    /// The pause shortcut, or nil when it is turned off or cannot be read.
    public var pauseCombo: HotKeyCombo? {
        Self.combo(pause, default: Self.defaultPause)
    }

    /// The call mode shortcut, or nil when it is turned off or cannot be read.
    public var callModeCombo: HotKeyCombo? {
        Self.combo(callMode, default: Self.defaultCallMode)
    }

    /// Throws when a shortcut is set but cannot be read, or when both are the
    /// same keys. `UserSettings.applied(to:)` calls this.
    public func check() throws {
        for (key, value) in [("hotKeys.pause", pause), ("hotKeys.callMode", callMode)] {
            if let value, !value.isEmpty, HotKeyCombo(parsing: value) == nil {
                throw UserSettingsError.invalidHotKey(key: key, value: value)
            }
        }
        if let pauseCombo, pauseCombo == callModeCombo {
            throw UserSettingsError.invalidHotKey(key: "hotKeys.callMode", value: pauseCombo.text)
        }
    }

    private static func combo(_ text: String?, default fallback: String) -> HotKeyCombo? {
        let chosen = text ?? fallback
        return chosen.isEmpty ? nil : HotKeyCombo(parsing: chosen)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case pause, callMode
    }
}
