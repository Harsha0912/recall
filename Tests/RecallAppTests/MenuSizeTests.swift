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
    state.pinHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+P")
    let pinned = size()
    #expect(pinned.width == normal.width)
    let target = FrontApp(name: String(repeating: "Long app ", count: 100), bundleID: "test")
    state.frontApp = target
    let combined = NSMenu()
    renderer.populate(combined, state: state)
    #expect(combined.item(withTitle: "Screen 2y · Mic 2y ago") != nil)
    #expect(combined.item(withTitle: "Pin This Window")?.keyEquivalent == "p")
    #expect(combined.item(withTitle: target.compactHideTitle)?.submenu != nil)
    let withApp = combined.size
    #expect(withApp.width == normal.width)
    #expect(withApp.height < 800 - 32)
    state.frontApp = nil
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
    state.pausedUntil = nil
    state.hasEverSaved = false
    state.learnEarlierHistory(false)
    #expect(state.isSetupUnfinished)
    let unfinished = size()
    for measured in [permission, failure, paused, unfinished] {
        #expect(measured.width == normal.width)
        #expect(measured.height > 0 && measured.height < 800 - 32)
    }
    print(
        "Menu sizes in points",
        normal,
        pinned,
        withApp,
        limited,
        long,
        permission,
        failure,
        paused
    )
}

@MainActor @Test func nativeMenuRoutesActionsAndRegisteredShortcuts() throws {
    var state = MenuState()
    state.lastTick = .recording
    state.isDatabaseOpen = true
    state.pauseHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+R")
    state.searchHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+F")
    state.pinHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+P")
    let app = FrontApp(name: String(repeating: "Long app ", count: 100), bundleID: "test")
    state.frontApp = app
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
    let pin = try #require(menu.item(withTitle: "Pin This Window"))
    #expect(pin.keyEquivalent == "p")
    #expect(pin.keyEquivalentModifierMask == [.control, .option, .command])
    try invoke(pin)
    #expect(actions.last == .pinFrontWindow)
    let hide = try #require(menu.item(withTitle: app.compactHideTitle))
    let hint = try #require(hide.toolTip)
    #expect(hint.contains(app.name))
    #expect(hint.contains("Claude and other Recall MCP clients"))
    #expect(hint.contains("recall context, recall search and the full-token API"))
    #expect(hint.contains("audio transcripts and local search stay available"))
    let filters = try #require(hide.submenu)
    #expect(filters.items.count == 6)
    for item in filters.items where !item.isSeparatorItem { try invoke(item) }
    #expect(
        Array(actions.suffix(5)) == [
            .setAppHide(app, .fifteenMinutes), .setAppHide(app, .oneHour),
            .setAppHide(app, .untilTomorrow), .setAppHide(app, .always), .settings(.hiddenApps),
        ]
    )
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
    #expect(actions.last == .openSettings)
    state.control = try JSONDecoder().decode(
        RecordingState.self,
        from: Data(#"{"paused":false}"#.utf8)
    )
    renderer.populate(menu, state: state)
    try invoke(
        try #require(menu.item(withTitle: "Video and Microphone Are Off: Saved Choices Lost…"))
    )
    #expect(actions.last == .settings(.recording))
    try invoke(try #require(menu.item(withTitle: "Search Recall…")))
    #expect(actions.last == .openSearchPage)
    try invoke(try #require(menu.item(withTitle: "Quit & Close AI Connections")))
    #expect(actions.last == .quitClosingConnections)
    try invoke(try #require(menu.item(withTitle: "Quit Recall")))
    #expect(actions.last == .quit)
    state.isDatabaseOpen = false
    state.openFailure = "synthetic failure"
    renderer.populate(menu, state: state)
    #expect(menu.item(withTitle: "Delete Recent")?.isEnabled == false)
    #expect(menu.item(withTitle: "Search Recall…")?.isEnabled == false)
    try invoke(try #require(menu.item(withTitle: "Retry")))
    #expect(actions.last == .retry)
}

@MainActor @Test func hideMenuExposesOriginalAppAndScopeBeforeActivation() throws {
    let original = FrontApp(
        name: String(repeating: "Long ", count: 100) + "Notes",
        bundleID: "test"
    )
    var state = MenuState()
    state.frontApp = original
    let renderer = StatusMenuRenderer { _ in
        Issue.record("Reading the accessibility label must not change sharing")
    }
    let menu = NSMenu()
    renderer.populate(menu, state: state)
    state.frontApp = FrontApp(name: "Other", bundleID: "other")
    let hide = try #require(menu.item(withTitle: original.compactHideTitle))
    #expect(hide.title.contains("…"))
    #expect(hide.title.hasSuffix(" from AI"))
    #expect(hide.submenu != nil)
    let label = try #require(hide.accessibilityLabel())
    #expect(label == "Hide screen data for \(original.name) from AI")
    let help = try #require(hide.accessibilityHelp())
    #expect(help == hide.toolTip)
    #expect(help.contains("Claude and other Recall MCP clients"))
    #expect(help.contains("Timed filters protect"))
    #expect(help.contains("Always hides past and future"))
}
