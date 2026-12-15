import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

private func flat(_ entries: [MenuEntry]) -> [MenuEntry] {
    entries.flatMap { entry -> [MenuEntry] in
        if case .submenu(_, let children) = entry { return flat(children) }
        return [entry]
    }
}

private func buttons(_ entries: [MenuEntry]) -> [MenuButton] {
    flat(entries).compactMap {
        if case .button(let button) = $0 { return button }
        return nil
    }
}

private func submenu(_ title: String, in entries: [MenuEntry]) -> [MenuEntry]? {
    for case .submenu(title, let children) in entries {
        return children
    }
    return nil
}

private func infoLines(_ entries: [MenuEntry]) -> [String] {
    entries.compactMap {
        if case .info(let text) = $0 { return text }
        return nil
    }
}

@Test func whileRecordingTheMenuOffersPauseAndTimedPauses() {
    var state = MenuState()
    state.lastTick = .recording
    state.momentCount = 42
    state.isDatabaseOpen = true
    state.pauseHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+R")

    let entries = MenuModel.entries(for: state)
    let titles = buttons(entries).map(\.title)

    #expect(infoLines(entries).contains("Recording"))
    #expect(infoLines(entries).contains("42 moments saved"))
    #expect(titles.contains("Pause recording"))
    let timed = buttons(submenu("Pause for", in: entries) ?? [])
    #expect(timed.map(\.title) == ["15 minutes", "1 hour"])
    #expect(!titles.contains("Resume recording"))
    #expect(!titles.contains("Retry"))
    let pause = buttons(entries).first { $0.action == .control(.pause) }
    #expect(pause?.shortcut == nil)
    #expect(timed.map(\.shortcut?.symbols) == [nil, "⌃⌥⌘R"])
    let deletes = buttons(submenu("Delete recent", in: entries) ?? [])
    #expect(
        deletes.map(\.title) == [
            "Last 5 minutes…", "Last 15 minutes…", "Last 60 minutes…", "Last day…",
        ]
    )
    #expect(deletes.map(\.action) == MenuModel.deleteChoices.map { .deleteLast(minutes: $0) })
    #expect(deletes.allSatisfy { $0.isEnabled })
    #expect(
        titles.suffix(4) == [
            "Request permissions…", "Open Accessibility Settings…", "Open data folder",
            "Quit Recall",
        ]
    )
}

@Test func todaysSummaryReplacesTheMomentCount() {
    var state = MenuState()
    state.momentCount = 42
    state.today = TodaySummary(apps: 6, searches: 14)
    let lines = infoLines(MenuModel.entries(for: state))
    #expect(lines.contains("Today: 6 apps, 14 web searches"))
    #expect(!lines.contains("42 moments saved"))
}

@Test func theMenuOpensNativeSearch() {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.searchHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+F")
    let search = buttons(MenuModel.entries(for: state)).first { $0.title == "Open search…" }
    #expect(search?.action == .openSearchPage)
    #expect(search?.isEnabled == true)
    #expect(search?.shortcut?.symbols == "⌃⌥⌘F")
}

@Test func theMenuCopiesContextForClaudeOnceTheDatabaseIsOpen() {
    var state = MenuState()
    state.contextHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+K")
    let closed = buttons(MenuModel.entries(for: state)).first { $0.action == .copyContext }
    #expect(closed?.isEnabled == false)
    state.isDatabaseOpen = true
    let copy = buttons(MenuModel.entries(for: state)).first { $0.action == .copyContext }
    #expect(copy?.title == "Copy context for Claude")
    #expect(copy?.isEnabled == true)
    #expect(copy?.shortcut?.symbols == "⌃⌥⌘K")
}

@Test func theMenuPinsTheFrontWindowWithItsShortcut() {
    var state = MenuState()
    state.pinHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+P")
    let closed = buttons(MenuModel.entries(for: state)).first { $0.action == .pinFrontWindow }
    #expect(closed?.isEnabled == false)
    state.isDatabaseOpen = true
    let pin = buttons(MenuModel.entries(for: state)).first { $0.action == .pinFrontWindow }
    #expect(pin?.title == "Pin this window")
    #expect(pin?.isEnabled == true)
    #expect(pin?.shortcut?.symbols == "⌃⌥⌘P")
}

@Test func theMenuHidesTheFrontAppFromClaudeOnlyWhenThereIsOne() {
    var state = MenuState()
    let titles = buttons(MenuModel.entries(for: state)).map(\.title)
    #expect(!titles.contains { $0.hasPrefix("Hide ") })
    let notes = FrontApp(name: "Notes", bundleID: "com.apple.Notes")
    state.frontApp = notes
    let all = buttons(MenuModel.entries(for: state))
    let hide = all.first { $0.action == .hideFromClaude(notes) }
    #expect(hide?.title == "Hide Notes from Claude")
    #expect(hide?.isEnabled == true)
    let order = all.map(\.title)
    let pinIndex = order.firstIndex(of: "Pin this window")
    let hideIndex = order.firstIndex(of: "Hide Notes from Claude")
    let connectIndex = order.firstIndex(of: "Connect to Claude Code…")
    #expect(pinIndex.map { $0 + 1 } == hideIndex)
    #expect(hideIndex.map { $0 + 1 } == connectIndex)
}

@Test func searchIsAvailableDuringStartupUnlessLockedOrAsleep() {
    func searchEnabled(_ state: MenuState) -> Bool? {
        buttons(MenuModel.entries(for: state)).first { $0.action == .openSearchPage }?.isEnabled
    }

    var state = MenuState()
    #expect(searchEnabled(state) == true)
    state.control.paused = true
    #expect(searchEnabled(state) == true)
    state.isAway = true
    #expect(searchEnabled(state) == false)
    state.isAway = false
    state.isAsleep = true
    #expect(searchEnabled(state) == false)
    state.isDatabaseOpen = true
    #expect(searchEnabled(state) == false)
    state.isAsleep = false
    #expect(searchEnabled(state) == true)
}

@Test func whenTheDatabaseFailsToOpenTheSearchItemIsOff() {
    var state = MenuState()
    state.openFailure = "recall.db was deleted or replaced while Recall was running"
    let search = buttons(MenuModel.entries(for: state)).first { $0.title == "Open search…" }
    #expect(search?.isEnabled == false)
}

@Test func whilePausedTheMenuOffersResumeOnly() {
    var state = MenuState()
    state.control.paused = true
    let titles = buttons(MenuModel.entries(for: state)).map(\.title)
    #expect(titles.contains("Resume recording"))
    #expect(!titles.contains("Pause recording"))
    #expect(submenu("Pause for", in: MenuModel.entries(for: state)) == nil)
}

@Test func switchesShowAsCheckmarks() {
    var state = MenuState()
    state.control = RecordingState(paused: false, callMode: true, visualRecordEnabled: false)
    let all = buttons(MenuModel.entries(for: state))
    #expect(all.first { $0.action == .control(.toggleCallMode) }?.isChecked == true)
    #expect(all.first { $0.action == .control(.toggleVisualRecord) }?.isChecked == false)
}

@Test func theLocalServerSwitchShowsWhetherTheServerIsOn() {
    var state = MenuState()
    let off = buttons(MenuModel.entries(for: state)).first { $0.action == .toggleLocalServer }
    #expect(off?.title == "Local server (search page)")
    #expect(off?.isChecked == false)
    #expect(off?.isEnabled == true)
    state.isServerEnabled = true
    let on = buttons(MenuModel.entries(for: state)).first { $0.action == .toggleLocalServer }
    #expect(on?.isChecked == true)
}

@Test func deleteWaitsForTheDatabaseAndAFailureOffersRetry() {
    var state = MenuState()
    state.openFailure = "wrong key"
    let entries = MenuModel.entries(for: state)
    #expect(infoLines(entries).contains("Error: wrong key"))
    #expect(buttons(entries).contains { $0.action == .retry })
    #expect(buttons(entries).filter { !$0.isEnabled }.count == 7)
}

@Test func sourceLinesAppearAsGreyText() {
    var state = MenuState()
    state.sourceLines = ["Screen text: recording, 3 moments", "Audio: not built yet"]
    let lines = infoLines(MenuModel.entries(for: state))
    #expect(lines.contains("Screen text: recording, 3 moments"))
    #expect(lines.contains("Audio: not built yet"))
}

@Test func thePhaseFollowsAFixedPriority() {
    var state = MenuState()
    #expect(state.phase == .starting)
    state.lastTick = .needsPermission
    #expect(state.phase == .needsPermission)
    state.isAway = true
    #expect(state.phase == .away)
    state.control.paused = true
    #expect(state.phase == .paused(until: nil))
    state.openFailure = "boom"
    #expect(state.phase == .error("boom"))
}

@Test func lockedAndPausedReportAsPausedInTheStatusFile() {
    var state = MenuState()
    state.isAway = true
    #expect(state.appStatus.state == .paused)
    #expect(state.appStatus.message == "screen locked")
    state.isAway = false
    state.lastTick = .failed("disk full")
    #expect(state.appStatus.state == .error)
    #expect(state.appStatus.message == "disk full")
}

@Test func setupItemsLiveInTheSettingsSubmenu() throws {
    let entries = try #require(submenu("Settings", in: MenuModel.entries(for: MenuState())))
    #expect(
        buttons(entries).map(\.action) == [
            .openAIApps, .browserAudioSettings, .requestPermissions, .openAccessibilitySettings,
            .openDataFolder,
        ]
    )
    let aiApps = try #require(buttons(entries).first { $0.action == .openAIApps })
    #expect(aiApps.title == "AI Apps…")
    #expect(aiApps.isEnabled)
    let login = try #require(entries.firstIndex(of: .loginItem))
    guard case .button(let next) = entries[login + 1] else {
        Issue.record("expected a button after Start at login")
        return
    }
    #expect(next.action == .requestPermissions)
}

@Test func whileTheDatabaseUpgradesTheMenuSaysHowFarItIs() {
    var state = MenuState()
    state.upgrade = UpgradeProgress(toVersion: 6, done: 420, total: 1_000)

    #expect(state.stateLine == "Upgrading the database: 420 of 1000 moments (42%)")
    #expect(state.appStatus.message == "Upgrading the database: 420 of 1000 moments (42%)")

    state.isDatabaseOpen = true
    #expect(state.stateLine == "Starting…")
}

@Test func theMenuOffersToConnectClaude() {
    let connect = buttons(MenuModel.entries(for: MenuState())).first {
        $0.title == "Connect to Claude Code…"
    }
    #expect(connect?.action == .connectClaude)
}

@Test func theClaudeReceiptShowsUnderConnectToClaude() {
    var state = MenuState()
    #expect(!infoLines(MenuModel.entries(for: state)).contains { $0.hasPrefix("Claude asked") })
    state.claudeLine = "Claude asked 4 times today, about 1.2k tokens"
    let entries = MenuModel.entries(for: state)
    let connect = entries.firstIndex {
        if case .button(let button) = $0 { return button.action == .connectClaude }
        return false
    }
    let line = entries.firstIndex(of: .info("Claude asked 4 times today, about 1.2k tokens"))
    #expect(line == connect.map { $0 + 1 })
}

@Test func theClaudeCommandUsesTheRecallInsideTheApp() {
    let setup = ClaudeSetup(
        recall: URL(fileURLWithPath: "/Users/a b/Applications/Recall.app/Contents/MacOS/recall"),
        dataDirectory: RecallConfig.defaultDataDirectory
    )
    #expect(
        setup.command
            == "claude mcp remove --scope user recall 2>/dev/null; "
            + "claude mcp add --scope user recall -- "
            + "'/Users/a b/Applications/Recall.app/Contents/MacOS/recall' mcp"
    )
}

@Test func theClaudeCommandPassesAnOtherDataFolder() {
    let setup = ClaudeSetup(
        recall: URL(fileURLWithPath: "/Applications/Recall.app/Contents/MacOS/recall"),
        dataDirectory: URL(fileURLWithPath: "/Volumes/it's mine/Recall")
    )
    #expect(
        setup.command
            == "claude mcp remove --scope user recall 2>/dev/null; "
            + "claude mcp add --scope user recall "
            + #"-e 'RECALL_DATA_DIR=/Volumes/it'\''s mine/Recall' "#
            + "-- '/Applications/Recall.app/Contents/MacOS/recall' mcp"
    )
}

@Test func theMenuSaysWhetherPrivateWindowsAreRecorded() {
    var state = MenuState()
    #expect(!infoLines(MenuModel.entries(for: state)).contains { $0.hasPrefix("Private windows") })

    state.recordsPrivateWindows = false
    #expect(infoLines(MenuModel.entries(for: state)).contains("Private windows: left out"))

    state.recordsPrivateWindows = true
    #expect(infoLines(MenuModel.entries(for: state)).contains("Private windows: recorded"))
}

@Test func aSearchShortcutConflictLeavesTheMenuAvailableWithRecoveryAdvice() {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.searchShortcutIssue = "Shortcut unavailable"
    let entries = MenuModel.entries(for: state)
    #expect(infoLines(entries).contains("Shortcut unavailable"))
    let search = buttons(entries).first { $0.action == .openSearchPage }
    #expect(search?.isEnabled == true)
    #expect(search?.shortcut == nil)
    #expect(!state.isServerEnabled)
}

@Test func googleDriveShowsOnlyInBuildsThatCanSignIn() throws {
    let plain = try #require(submenu("Settings", in: MenuModel.entries(for: MenuState())))
    #expect(!buttons(plain).contains { $0.action == .toggleGoogleDrive })

    var state = MenuState()
    state.googleDrive = GoogleDriveStatus(isOn: true, note: "Drive is full.")
    let settings = try #require(submenu("Settings", in: MenuModel.entries(for: state)))
    let drive = try #require(buttons(settings).first { $0.action == .toggleGoogleDrive })

    #expect(drive.title == "Keep old video and audio on Google Drive")
    #expect(drive.isChecked)
    #expect(infoLines(settings) == ["Drive is full."])
    #expect(!buttons(settings).contains { $0.action == .signInToGoogleDrive })
}

@Test func anExpiredGoogleSignInOffersToSignInAgain() throws {
    var state = MenuState()
    state.googleDrive = GoogleDriveStatus(isOn: true, needsSignIn: true)
    let settings = try #require(submenu("Settings", in: MenuModel.entries(for: state)))

    #expect(buttons(settings).contains { $0.action == .signInToGoogleDrive })
}

@Test func verificationLaunchSkipsAssistantSetupBeforeCommandResolution() {
    let setup = ClaudeSetup.forThisApp(
        dataDirectory: URL(fileURLWithPath: "/fixture", isDirectory: true),
        marked: true
    ) {
        Issue.record("Verification must skip assistant setup")
        return URL(fileURLWithPath: "/unused", isDirectory: false)
    }
    #expect(setup == nil)
}
