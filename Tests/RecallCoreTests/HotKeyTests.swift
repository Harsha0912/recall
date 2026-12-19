import Foundation
import RecallCore
import Testing

@Test func hotKeyTextIsReadWithAnyCaseAndSpaces() throws {
    let combo = try #require(HotKeyCombo(parsing: " Ctrl + Option + CMD + r "))
    #expect(combo.key == "R")
    #expect(combo.control && combo.option && combo.command && !combo.shift)
    #expect(combo.keyCode == 0x0F)
    #expect(combo.symbols == "⌃⌥⌘R")
    #expect(combo.text == "ctrl+opt+cmd+R")
}

@Test func hotKeysNeedAModifierAndOneLetterDigitOrSpace() {
    #expect(HotKeyCombo(parsing: "R") == nil)
    #expect(HotKeyCombo(parsing: "shift+R") == nil)
    #expect(HotKeyCombo(parsing: "ctrl+F13") == nil)
    #expect(HotKeyCombo(parsing: "hyper+R") == nil)
    #expect(HotKeyCombo(parsing: "") == nil)
    #expect(HotKeyCombo(parsing: "cmd+shift+5")?.keyCode == 0x17)
}

@Test func hotKeySettingsUseTheDefaultsAndAnEmptyStringTurnsOneOff() {
    let defaults = HotKeySettings()
    #expect(defaults.pauseCombo?.text == "ctrl+opt+cmd+R")
    #expect(defaults.callModeCombo == nil)
    #expect(defaults.searchCombo?.text == "opt+F")
    #expect(defaults.contextCombo == nil)
    #expect(defaults.pinCombo == nil)
    #expect(defaults.replayCombo == nil)
    let off = HotKeySettings(pause: "", callMode: "ctrl+shift+K")
    #expect(off.pauseCombo == nil)
    #expect(off.callModeCombo?.symbols == "⌃⇧K")
}

@Test func anExistingOptionFBindingKeepsThePreviousSearchDefault() throws {
    for key in ["pause", "callMode", "context", "pin", "replay"] {
        let data = Data(#"{"hotKeys": {"\#(key)": " Option + f "}}"#.utf8)
        let keys = try UserSettings.decode(from: data).applied(to: RecallConfig()).hotKeys
        #expect(keys.searchCombo?.text == "ctrl+opt+cmd+F")
        let bindings = [
            "pause": keys.pauseCombo, "callMode": keys.callModeCombo, "context": keys.contextCombo,
            "pin": keys.pinCombo, "replay": keys.replayCombo,
        ]
        #expect(bindings[key]??.text == "opt+F")
    }
}

@Test func explicitSearchChoicesTakePriorityWhenOptionFIsTaken() throws {
    for choice in ["", "ctrl+K"] {
        let data = Data(#"{"hotKeys": {"search": "\#(choice)", "pin": "opt+F"}}"#.utf8)
        let keys = try UserSettings.decode(from: data).applied(to: RecallConfig()).hotKeys
        #expect(keys.searchCombo?.text == (choice.isEmpty ? nil : choice))
        #expect(keys.pinCombo?.text == "opt+F")
    }
}

@Test func configFileHotKeysAreCheckedLikeOtherSettings() throws {
    let good = Data(#"{"hotKeys": {"pause": "ctrl+opt+P"}}"#.utf8)
    let config = try UserSettings.decode(from: good).applied(to: RecallConfig())
    #expect(config.hotKeys.pauseCombo?.text == "ctrl+opt+P")
    #expect(config.hotKeys.callModeCombo == nil)

    let misspelled = Data(#"{"hotKeys": {"paused": "ctrl+opt+P"}}"#.utf8)
    #expect(
        throws: UserSettingsError.unknownKeys(
            ["hotKeys.paused"],
            allowed: [
                "hotKeys.pause", "hotKeys.callMode", "hotKeys.search", "hotKeys.context",
                "hotKeys.pin", "hotKeys.replay",
            ]
        )
    ) {
        try UserSettings.decode(from: misspelled)
    }

    let unreadable = Data(#"{"hotKeys": {"pause": "R"}}"#.utf8)
    #expect(throws: UserSettingsError.invalidHotKey(key: "hotKeys.pause", value: "R")) {
        try UserSettings.decode(from: unreadable).applied(to: RecallConfig())
    }

    let same = Data(#"{"hotKeys": {"pause": "cmd+opt+ctrl+C", "callMode": "ctrl+opt+cmd+C"}}"#.utf8)
    #expect(
        throws: UserSettingsError.invalidHotKey(key: "hotKeys.callMode", value: "ctrl+opt+cmd+C")
    ) {
        try UserSettings.decode(from: same).applied(to: RecallConfig())
    }

    let searchClash = Data(#"{"hotKeys": {"search": "ctrl+opt+cmd+R"}}"#.utf8)
    #expect(
        throws: UserSettingsError.invalidHotKey(key: "hotKeys.search", value: "ctrl+opt+cmd+R")
    ) {
        try UserSettings.decode(from: searchClash).applied(to: RecallConfig())
    }

    let contextClash = Data(#"{"hotKeys": {"search": "opt+F", "context": "opt+F"}}"#.utf8)
    #expect(
        throws: UserSettingsError.invalidHotKey(key: "hotKeys.context", value: "opt+F")
    ) {
        try UserSettings.decode(from: contextClash).applied(to: RecallConfig())
    }
}

@Test func pinHotKeyIsReadFromTheConfigFileAndCanBeTurnedOff() throws {
    let moved = Data(#"{"hotKeys": {"pin": "ctrl+shift+P"}}"#.utf8)
    let config = try UserSettings.decode(from: moved).applied(to: RecallConfig())
    #expect(config.hotKeys.pinCombo?.text == "ctrl+shift+P")

    let off = Data(#"{"hotKeys": {"pin": ""}}"#.utf8)
    #expect(try UserSettings.decode(from: off).applied(to: RecallConfig()).hotKeys.pinCombo == nil)

    let clash = Data(#"{"hotKeys": {"pause": "ctrl+opt+cmd+P", "pin": "ctrl+opt+cmd+P"}}"#.utf8)
    #expect(
        throws: UserSettingsError.invalidHotKey(key: "hotKeys.pin", value: "ctrl+opt+cmd+P")
    ) {
        try UserSettings.decode(from: clash).applied(to: RecallConfig())
    }
}

@Test func replayHotKeyIsReadFromTheConfigFileAndCanBeTurnedOff() throws {
    let moved = Data(#"{"hotKeys": {"replay": "ctrl+shift+T"}}"#.utf8)
    let config = try UserSettings.decode(from: moved).applied(to: RecallConfig())
    #expect(config.hotKeys.replayCombo?.text == "ctrl+shift+T")

    let off = Data(#"{"hotKeys": {"replay": ""}}"#.utf8)
    #expect(
        try UserSettings.decode(from: off).applied(to: RecallConfig()).hotKeys.replayCombo == nil
    )

    let clash = Data(#"{"hotKeys": {"pin": "ctrl+opt+cmd+J", "replay": "ctrl+opt+cmd+J"}}"#.utf8)
    #expect(
        throws: UserSettingsError.invalidHotKey(key: "hotKeys.replay", value: "ctrl+opt+cmd+J")
    ) {
        try UserSettings.decode(from: clash).applied(to: RecallConfig())
    }
    #expect(HotKeySettings().replayCombo == nil)
}

@Test func anExistingBindingOnTheFormerReplayShortcutKeepsItsKey() throws {
    for key in ["pause", "callMode", "search", "context", "pin"] {
        let older = Data(#"{"hotKeys": {"\#(key)": "ctrl+opt+cmd+T"}}"#.utf8)
        let settings = try UserSettings.decode(from: older)
        let config = try settings.applied(to: RecallConfig())
        let keys = config.hotKeys
        try keys.check()
        let kept = [
            "pause": keys.pauseCombo, "callMode": keys.callModeCombo, "search": keys.searchCombo,
            "context": keys.contextCombo, "pin": keys.pinCombo,
        ]
        #expect(kept[key]??.text == "ctrl+opt+cmd+T")
        #expect(keys.replayCombo == nil)
    }
}

@Test func anOlderConfigKeepsItsExplicitKeysWithoutAddingReplay() throws {
    let older = Data(#"{"hotKeys": {"pause": "ctrl+opt+cmd+R", "search": "ctrl+opt+cmd+F"}}"#.utf8)
    let keys = try UserSettings.decode(from: older).applied(to: RecallConfig()).hotKeys
    try keys.check()
    #expect(keys.replayCombo == nil)
    #expect(keys.pauseCombo?.text == "ctrl+opt+cmd+R" && keys.searchCombo?.text == "ctrl+opt+cmd+F")
}

@Test func anExplicitReplayOnATakenKeyIsStillAnError() {
    let taken = HotKeySettings(search: "ctrl+opt+cmd+T", replay: "ctrl+opt+cmd+T")
    #expect(throws: UserSettingsError.invalidHotKey(key: "hotKeys.replay", value: "ctrl+opt+cmd+T"))
    {
        try taken.check()
    }
    let bad = HotKeySettings(replay: "ctrl+opt+cmd+NotAKey")
    #expect(
        throws: UserSettingsError.invalidHotKey(
            key: "hotKeys.replay",
            value: "ctrl+opt+cmd+NotAKey"
        )
    ) {
        try bad.check()
    }
    #expect(HotKeySettings(pin: "ctrl+opt+cmd+T", replay: "").replayCombo == nil)
}

@Test func replayConflictsWithDefaultPauseOrExplicitSearch() {
    let defaults = [HotKeySettings.defaultPause, HotKeySettings.defaultSearch]
    for combo in defaults {
        let config = Data(#"{"hotKeys": {"search": "opt+F", "replay": "\#(combo)"}}"#.utf8)
        #expect(throws: UserSettingsError.invalidHotKey(key: "hotKeys.replay", value: combo)) {
            try UserSettings.decode(from: config).applied(to: RecallConfig())
        }
    }
}

@Test func optionalGlobalActionsRemainAvailableWhenExplicitlyBound() throws {
    let settings = HotKeySettings(
        callMode: "ctrl+opt+cmd+C",
        context: "ctrl+opt+cmd+K",
        pin: "ctrl+opt+cmd+P",
        replay: "ctrl+opt+cmd+T"
    )
    try settings.check()
    #expect(settings.callModeCombo?.key == "C")
    #expect(settings.contextCombo?.key == "K")
    #expect(settings.pinCombo?.key == "P")
    #expect(settings.replayCombo?.key == "T")
}
