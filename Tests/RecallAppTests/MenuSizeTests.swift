import AppKit
import RecallCore
import Testing

@testable import RecallApp

@MainActor
@Test func diagnosticMenuSize() {
    var state = MenuState()
    state.control.callMode = true
    state.isDatabaseOpen = true
    state.lastTick = .recording
    state.recordsPrivateWindows = true
    state.lastScreenText = Date().addingTimeInterval(-50)
    state.lastMicEnd = Date().addingTimeInterval(-1200)
    state.searchHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+F")
    state.pauseHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+R")
    state.contextHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+K")
    state.sourceLines = [
        "Screen text: recording, 3 moments", "Audio: mic recording, system recording",
    ]
    let renderer = StatusMenuRenderer { _ in
        Issue.record("Opening the menu must not run a command")
    }
    func size() -> NSSize {
        let menu = NSMenu()
        renderer.populate(menu, state: state)
        return menu.size
    }
    let normal = size()
    state.lastScreenText = Date().addingTimeInterval(-888 * 86400)
    state.lastMicEnd = Date().addingTimeInterval(-888 * 86400)
    #expect(size() == normal)
    state.sourceLines[1] =
        "Audio: mic recording, system recording (silenced: the privacy check could not verify a browser window while another app was playing sound)"
    let limited = size()
    state.sourceLines.append(String(repeating: "Long diagnostic ", count: 100))
    let long = size()
    #expect(normal.width > 0 && normal.width <= 320)
    #expect(normal.height > 0 && normal.height < 800 - 32)
    #expect(limited.width == normal.width)
    #expect(long == limited)
    #expect(long.height < 800 - 32)
    #expect(
        Array(SettingsSection.diagnostics.entries(for: state).suffix(3))
            == state.sourceLines.map(MenuEntry.info)
    )
    state.sourceLines.append("Visual record: stopped (needs Screen Recording permission)")
    let permission = size()
    state.openFailure = String(repeating: "Synthetic error ", count: 100)
    let failure = size()
    state.openFailure = nil
    state.control.paused = true
    state.pausedUntil = Date(timeIntervalSince1970: 1_800_000_000)
    let paused = size()
    for measured in [permission, failure, paused] {
        #expect(measured.width == normal.width)
        #expect(measured.height > 0 && measured.height < 800 - 32)
    }
    print("Menu sizes in points", normal, limited, long, permission, failure, paused)
}

@MainActor @Test func nativeMenuRoutesActionsAndRegisteredShortcuts() throws {
    var state = MenuState()
    state.lastTick = .recording
    state.isDatabaseOpen = true
    state.pauseHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+R")
    state.searchHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+F")
    var actions: [MenuAction] = []
    let renderer = StatusMenuRenderer { actions.append($0) }
    func invoke(_ item: NSMenuItem) throws {
        let target = try #require(item.target as? StatusMenuRenderer)
        let selector = try #require(item.action)
        try #require(target === renderer && item.isEnabled && target.responds(to: selector))
        _ = target.perform(selector, with: item)
    }
    let menu = NSMenu()
    renderer.populate(menu, state: state)
    let search = try #require(menu.item(withTitle: "Search Recall…"))
    #expect(search.keyEquivalent == "f")
    #expect(search.keyEquivalentModifierMask == [.control, .option, .command])
    let pause = try #require(menu.item(withTitle: "Pause Recording"))
    #expect(pause.keyEquivalent.isEmpty)
    try invoke(pause)
    #expect(actions == [.control(.pause)])
    let timed = try #require(menu.item(withTitle: "Pause For")?.submenu)
    #expect(timed.items.map(\.keyEquivalent) == ["", "r"])
    try invoke(timed.items[1])
    #expect(actions.last == .control(.pauseFor(minutes: 60)))
    let deletion = try #require(menu.item(withTitle: "Delete Recent")?.submenu)
    for item in deletion.items { try invoke(item) }
    #expect(Array(actions.suffix(4)) == MenuModel.deleteChoices.map { .deleteLast(minutes: $0) })
    state.control.paused = true
    renderer.populate(menu, state: state)
    let resume = try #require(menu.item(withTitle: "Resume Recording"))
    #expect(resume.keyEquivalent == "r")
    #expect(menu.item(withTitle: "Pause For") == nil)
    try invoke(resume)
    #expect(actions.last == .control(.resume))
    state.control.paused = false
    state.control.callMode = true
    state.sourceLines = ["Audio: mic recording, system recording (silenced: privacy)"]
    renderer.populate(menu, state: state)
    let warning = try #require(menu.item(withTitle: "System Audio Limited…"))
    try invoke(warning)
    #expect(actions.last == .settings(.diagnostics))
    state.lastTick = .needsPermission
    renderer.populate(menu, state: state)
    try invoke(try #require(menu.item(withTitle: "Review Permissions…")))
    #expect(actions.last == .settings(.permissions))
    try invoke(try #require(menu.item(withTitle: "Settings…")))
    #expect(actions.last == .settings(.general))
    try invoke(try #require(menu.item(withTitle: "Search Recall…")))
    #expect(actions.last == .openSearchPage)
    state.isDatabaseOpen = false
    state.openFailure = "synthetic failure"
    renderer.populate(menu, state: state)
    #expect(menu.item(withTitle: "Delete Recent")?.isEnabled == false)
    #expect(menu.item(withTitle: "Search Recall…")?.isEnabled == false)
    try invoke(try #require(menu.item(withTitle: "Retry")))
    #expect(actions.last == .retry)
}
