public struct HotKeySettings: Equatable, Codable, Sendable {
    public static let defaultPause = "ctrl+opt+cmd+R"
    public static let defaultCallMode = "ctrl+opt+cmd+C"

    public var pause: String?
    public var callMode: String?

    public init(pause: String? = nil, callMode: String? = nil) {
        self.pause = pause
        self.callMode = callMode
    }

    public var pauseCombo: HotKeyCombo? {
        Self.combo(pause, default: Self.defaultPause)
    }

    public var callModeCombo: HotKeyCombo? {
        Self.combo(callMode, default: Self.defaultCallMode)
    }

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
