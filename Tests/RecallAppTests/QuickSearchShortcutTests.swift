import AppKit
import RecallCore
import Testing

@testable import RecallApp

@MainActor
struct QuickSearchShortcutTests {
    private enum Conflict: Error { case taken }

    @MainActor
    private final class Registry {
        var saved: String?
        var writes = 0
        var live: Set<HotKeyCombo> = []
        var events: [String] = []
        var occupied: Set<HotKeyCombo> = []
        var displayed: HotKeyCombo?
        var issue: String?

        func make(configured: String = HotKeySettings.defaultSearch) -> QuickSearchShortcut {
            QuickSearchShortcut(
                configured: HotKeyCombo(parsing: configured),
                saved: saved,
                save: {
                    self.saved = $0; self.writes += 1
                },
                register: { key in
                    guard !self.occupied.contains(key), self.live.insert(key).inserted else {
                        throw Conflict.taken
                    }
                    self.events.append("bind " + key.text)
                    return {
                        self.live.remove(key)
                        self.events.append("free " + key.text)
                    }
                },
                changed: {
                    self.displayed = $0; self.issue = $1
                }
            )
        }
    }

    @Test func aChosenTwoKeyCombinationReplacesTheOldBindingAndResetRestoresIt() throws {
        let registry = Registry()
        let shortcut = registry.make(configured: "ctrl+opt+K")
        #expect(registry.writes == 0)
        #expect(shortcut.active?.text == "ctrl+opt+K")
        shortcut.startListening()
        shortcut.record(keyCode: 0x03, modifiers: [.option])
        #expect(!shortcut.listening)
        #expect(shortcut.active?.symbols == "⌥F")
        #expect(registry.saved == "opt+F")
        #expect(registry.displayed == shortcut.active)
        #expect(registry.events == ["bind ctrl+opt+K", "bind opt+F", "free ctrl+opt+K"])
        #expect(registry.live.count == 1)
        shortcut.restore()
        #expect(!shortcut.overridden)
        #expect(registry.live.count == 1)
        #expect(registry.saved == nil)
        #expect(registry.displayed?.text == "ctrl+opt+K")
    }

    @Test func anotherAppsShortcutCannotDisplaceTheWorkingChoice() throws {
        let registry = Registry()
        registry.occupied.insert(try #require(HotKeyCombo(parsing: "cmd+7")))
        let shortcut = registry.make(configured: "opt+K")
        shortcut.startListening()
        shortcut.record(keyCode: 0x1A, modifiers: [.command])
        #expect(registry.writes == 0)
        #expect(registry.displayed?.text == "opt+K")
        #expect(shortcut.issue?.contains("unavailable") == true)
        #expect(shortcut.issue?.contains("⌥K") == true)
        #expect(registry.events == ["bind opt+K"])
        registry.occupied.removeAll()
        shortcut.startListening()
        shortcut.record(keyCode: 0x1A, modifiers: [.command])
        #expect(registry.displayed?.text == "cmd+7")
        #expect(registry.live.count == 1)
        #expect(shortcut.issue == nil)
    }

    @Test func aSavedBindingSurvivesRestartAndAFailedRestoreLeavesThePreviousOptionAlone() throws {
        let registry = Registry()
        registry.saved = "ctrl+3"
        let shortcut = registry.make()
        #expect(shortcut.active?.text == "ctrl+3")
        #expect(registry.writes == 0)
        let afterRestart = Registry()
        afterRestart.saved = registry.saved
        afterRestart.occupied.insert(try #require(shortcut.active))
        let fallback = afterRestart.make()
        #expect(fallback.active?.text == HotKeySettings.defaultSearch)
        #expect(fallback.issue?.contains("unavailable") == true)
        #expect(afterRestart.saved == "ctrl+3")
        #expect(afterRestart.writes == 0)
    }

    @Test func clearDisablesSearchAndAnEmptyConfiguredShortcutStaysOff() {
        let registry = Registry()
        let shortcut = registry.make()
        shortcut.choose(nil)
        #expect(registry.saved == "")
        #expect(registry.live.isEmpty)
        #expect(registry.make().active == nil)
        let empty = Registry()
        #expect(empty.make(configured: "").active == nil)
        #expect(empty.writes == 0)
    }

    @Test func noCapturingOutsideThePickerAndEscapeAlwaysCancels() {
        let registry = Registry()
        let shortcut = registry.make()
        shortcut.record(keyCode: 0x03, modifiers: [.option])
        #expect(registry.writes == 0)
        shortcut.startListening()
        shortcut.record(keyCode: 0x03, modifiers: [])
        #expect(shortcut.listening)
        #expect(shortcut.issue != nil)
        shortcut.record(keyCode: 0x03, modifiers: [.shift])
        #expect(shortcut.listening)
        shortcut.record(keyCode: 53, modifiers: [])
        #expect(!shortcut.listening)
        #expect(registry.writes == 0)
        #expect(registry.live.count == 1)
    }

    @Test func commonMacCommandsRemainWithTheCurrentApp() {
        let registry = Registry()
        let shortcut = registry.make(configured: "opt+F")
        shortcut.startListening()
        for code: UInt16 in [0x08, 0x0D, 0x09, 0x07, 0x0C, 0x06, 0x03, 0x31] {
            #expect(!shortcut.record(keyCode: code, modifiers: [.command]))
            #expect(shortcut.issue?.contains("reserved") == true)
            #expect(shortcut.listening)
            #expect(shortcut.active?.text == "opt+F")
        }
        #expect(!shortcut.record(keyCode: 15, modifiers: [.command, .option]))
        #expect(!shortcut.record(keyCode: 13, modifiers: [.command], repeated: true))
        #expect(registry.events == ["bind opt+F"])
        #expect(registry.writes == 0)
        let restored = Registry()
        restored.saved = "cmd+C"
        let fallback = restored.make(configured: "ctrl+F")
        #expect(fallback.active?.text == "ctrl+F")
        #expect(restored.events == ["bind ctrl+F"])
        #expect(restored.writes == 0)
    }

    @Test func spaceIsAnAvailableChoiceAndItsMenuEquivalentIsOneCharacter() throws {
        let choice = try #require(
            HotKeyCombo(keyCode: 0x31, control: true, option: false, command: false, shift: true)
        )
        #expect(choice.text == "ctrl+shift+SPACE")
        #expect(choice.symbols == "⌃⇧Space")
        #expect(choice.menuKey == " ")
        #expect(HotKeyCombo(parsing: choice.text) == choice)
        #expect(HotKeyCombo(parsing: "cmd+Y")?.menuKey == "y")
    }
}
