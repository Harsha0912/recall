public struct HotKeySettings: Equatable, Codable, Sendable {
    public static let defaultPause = "ctrl+opt+cmd+R"
    public static let defaultCallMode = "ctrl+opt+cmd+C"
    public static let defaultSearch = "ctrl+opt+cmd+F"
    public static let defaultContext = "ctrl+opt+cmd+K"
    public static let defaultPin = "ctrl+opt+cmd+P"
    public static let defaultReplay = "ctrl+opt+cmd+T"

    public var pause: String?
    public var callMode: String?
    public var search: String?
    public var context: String?
    public var pin: String?
    public var replay: String?

    public init(
        pause: String? = nil,
        callMode: String? = nil,
        search: String? = nil,
        context: String? = nil,
        pin: String? = nil,
        replay: String? = nil
    ) {
        self.pause = pause
        self.callMode = callMode
        self.search = search
        self.context = context
        self.pin = pin
        self.replay = replay
    }

    public var pauseCombo: HotKeyCombo? {
        Self.combo(pause, default: Self.defaultPause)
    }

    public var callModeCombo: HotKeyCombo? {
        Self.combo(callMode, default: Self.defaultCallMode)
    }

    public var searchCombo: HotKeyCombo? {
        Self.combo(search, default: Self.defaultSearch)
    }

    public var contextCombo: HotKeyCombo? {
        Self.combo(context, default: Self.defaultContext)
    }

    public var pinCombo: HotKeyCombo? {
        Self.combo(pin, default: Self.defaultPin)
    }

    public var replayCombo: HotKeyCombo? {
        guard replay == nil else { return Self.combo(replay, default: Self.defaultReplay) }
        let fallback = HotKeyCombo(parsing: Self.defaultReplay)
        let taken = [pauseCombo, callModeCombo, searchCombo, contextCombo, pinCombo]
        return taken.contains(fallback) ? nil : fallback
    }

    public func check() throws {
        let named = [
            ("hotKeys.pause", pause, pauseCombo),
            ("hotKeys.callMode", callMode, callModeCombo),
            ("hotKeys.search", search, searchCombo),
            ("hotKeys.context", context, contextCombo),
            ("hotKeys.pin", pin, pinCombo),
            ("hotKeys.replay", replay, replayCombo),
        ]
        var taken: Set<HotKeyCombo> = []
        for (key, value, combo) in named {
            if let value, !value.isEmpty, HotKeyCombo(parsing: value) == nil {
                throw UserSettingsError.invalidHotKey(key: key, value: value)
            }
            if let combo, !taken.insert(combo).inserted {
                throw UserSettingsError.invalidHotKey(key: key, value: combo.text)
            }
        }
    }

    private static func combo(_ text: String?, default fallback: String) -> HotKeyCombo? {
        let chosen = text ?? fallback
        return chosen.isEmpty ? nil : HotKeyCombo(parsing: chosen)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case pause, callMode, search, context, pin, replay
    }
}
