public struct HotKeySettings: Equatable, Codable, Sendable {
    public static let defaultPause = "ctrl+opt+cmd+R"
    public static let defaultSearch = "opt+F"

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
        callMode.flatMap(HotKeyCombo.init(parsing:))
    }

    public var searchCombo: HotKeyCombo? {
        if let search { return HotKeyCombo(parsing: search) }
        let preferred = HotKeyCombo(parsing: Self.defaultSearch)
        if [pauseCombo, callModeCombo, contextCombo, pinCombo, replayCombo].contains(preferred) {
            return HotKeyCombo(parsing: "ctrl+opt+cmd+F")
        }
        return preferred
    }

    public var contextCombo: HotKeyCombo? {
        context.flatMap(HotKeyCombo.init(parsing:))
    }

    public var pinCombo: HotKeyCombo? {
        pin.flatMap(HotKeyCombo.init(parsing:))
    }

    public var replayCombo: HotKeyCombo? {
        replay.flatMap(HotKeyCombo.init(parsing:))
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
