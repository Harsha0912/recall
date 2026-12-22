import AppKit
import RecallCore
import RecallKit
import SwiftUI
import Testing

@testable import RecallApp

@MainActor
struct ViewerSettingsTests {
    private func settings(in folder: URL) -> SettingsModel {
        SettingsModel(
            dataDirectory: folder,
            usage: { nil },
            handle: { _ in Issue.record("Unexpected settings action") }
        )
    }

    @Test(arguments: [MeetingApp.teams, .zoom, .meet])
    func settingsSayACallsSoundIsWaitingAsTheMenuDoes(_ app: MeetingApp) throws {
        let call = MeetingEndpoint(app: app, pid: 42)
        let controller = MeetingController(
            preferences: [app: .ask],
            eligible: { true },
            save: { _, _ in },
            renew: { _, _ in true },
            endAudio: {},
            schedulesChecks: false
        )
        func confirm() throws {
            let check = try #require(controller.beginCheck())
            controller.complete(check, signal: .confirmed(call))
        }
        let page = settings(
            in: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        )
        page.meetings = controller
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .recording
        state.sourceLines = ["Audio: mic recording, system waiting to retry (synthetic)"]
        page.present(.diagnostics, state: state)
        let warning = MenuEntry.info(MenuState.AudioIssue.unavailable.rawValue)
        #expect(page.shown.meetingCaption == nil)
        #expect(!page.entries.contains(warning))
        try confirm()
        controller.respond(to: try #require(controller.status.offer), accept: true)
        try confirm()
        #expect(page.shown.meetingCaption == app.displayName + " · Waiting to record its sound")
        #expect(page.entries.contains(warning))
        state.sourceLines = ["Audio: mic recording, system off, 0 clips saved"]
        page.state = state
        #expect(page.shown.meetingCaption == app.displayName + " · Waiting to record its sound")
        state.sourceLines = ["Audio: mic recording, system stopping, 0 clips saved"]
        page.state = state
        #expect(page.shown.meetingCaption == app.displayName + " · Waiting to record its sound")
        #expect(!page.entries.contains(warning))
        #expect(AudioCapture(page.shown).unknown == [.system])
        for status in ["still closing", "not answering"] {
            state.sourceLines = ["Audio: mic recording, system \(status), 0 clips saved"]
            page.state = state
            #expect(
                page.shown.meetingCaption == app.displayName + " · Waiting to record its sound"
            )
        }
        state.sourceLines = ["Audio: mic recording, system recording, 0 clips saved"]
        page.state = state
        #expect(page.shown.meetingCaption == controller.status.caption)
        #expect(!page.entries.contains(warning))
        controller.suspend()
        #expect(page.shown.meetingCaption == nil)
    }

    private func viewer() -> SearchPanelController {
        _ = NSApplication.shared
        let panel = SearchPanelController()
        panel.hasModalWindow = { false }
        panel.frontmost = { nil }
        panel.pointer = { NSPoint(x: 100, y: 100) }
        panel.displays = {
            [PanelDisplay(id: 1, visible: NSRect(x: 0, y: 0, width: 900, height: 640))]
        }
        panel.present = { _ in }
        panel.restore = { _ in Issue.record("Unexpected app activation") }
        return panel
    }

    @Test func sidebarRowsAreTheSameHeight() async throws {
        _ = NSApplication.shared
        let page = settings(
            in: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        )
        page.present(.shortcuts, state: MenuState())
        let host = NSHostingView(rootView: SettingsView(model: page))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        var last: [CGFloat] = []
        var steady = 0
        func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView,
                table.numberOfRows >= SettingsSection.allCases.count
            {
                return table
            }
            for child in view.subviews {
                if let table = table(in: child) { return table }
            }
            return nil
        }
        for _ in 0..<400 {
            host.layoutSubtreeIfNeeded()
            if let table = table(in: host) {
                let heights = (0..<table.numberOfRows).map { table.rect(ofRow: $0).height }
                steady = heights == last ? steady + 1 : 0
                last = heights
                if steady == 10 {
                    let same = Dictionary(grouping: heights) { ($0 * 2).rounded() }.values
                    #expect(same.map(\.count).max() == SettingsSection.allCases.count, "\(heights)")
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("The Settings sidebar never settled")
    }

    @Test func pinnedSettingsSurviveSectionAndAppSwitchesUntilCommandW() throws {
        let panel = viewer()
        defer { panel.dismiss() }
        let state = MenuState()
        let page = settings(
            in: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        )
        page.present(.aiApps, state: state)
        panel.show(search: nil, state: state, settings: page) { _ in false }
        let window = try #require(panel.window)
        let model = try #require(panel.model)
        #expect(!model.searchStarted && page.firstSearchExpanded)
        #expect(window.styleMask.contains(.resizable))
        panel.toggleKeepOpen()
        let small = NSSize(width: 620, height: 360)
        window.setContentSize(small)
        page.present(.shortcuts, state: state)
        panel.show(search: nil, state: state, settings: page) { _ in false }
        let resign = Notification(name: NSWindow.didResignKeyNotification, object: window)
        panel.windowDidResignKey(resign)
        #expect(panel.window === window && window.frame.size == small)
        #expect(model.settings?.section == .shortcuts && panel.keepOpen.on)
        #expect(!page.firstSearchExpanded)
        panel.show(search: nil, state: state) { _ in false }
        #expect(panel.model === model && model.searchStarted && model.settings == nil)
        #expect(panel.keepOpen.on && panel.window === window)
        panel.show(search: nil, state: state, settings: page) { _ in false }
        #expect(panel.handle(13, .command))
        #expect(panel.window == nil && panel.model == nil && !panel.keepOpen.on)
        panel.show(search: nil, state: state, settings: page) { _ in false }
        let next = try #require(panel.window)
        let lostKey = Notification(name: NSWindow.didResignKeyNotification, object: next)
        panel.hasModalWindow = { true }
        panel.windowDidResignKey(lostKey)
        #expect(panel.window === next && panel.model?.settings === page)
        panel.hasModalWindow = { false }
        panel.windowDidResignKey(lostKey)
        #expect(panel.window == nil)
    }

    @Test func pinnedSettingsYieldToSetupAndFloatAgainOnReturn() throws {
        let panel = viewer()
        defer { panel.dismiss() }
        let state = MenuState()
        let page = settings(
            in: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        )
        page.present(.shortcuts, state: state)
        panel.show(search: nil, state: state, settings: page) { _ in false }
        let window = try #require(panel.window)
        let setup = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        panel.toggleKeepOpen()
        panel.windowDidResignKey(
            Notification(name: NSWindow.didResignKeyNotification, object: window)
        )
        panel.yieldToSetupWindow(setup)
        #expect(window.level == .normal && panel.keepOpen.on)
        #expect(panel.model?.settings === page && !window.isVisible && !setup.isVisible)
        panel.windowDidBecomeKey(
            Notification(name: NSWindow.didBecomeKeyNotification, object: window)
        )
        #expect(window.level == .floating && panel.keepOpen.on)
    }

    @Test func smallSettingsKeepsThePinInsideTheViewer() async throws {
        let panel = viewer()
        defer { panel.dismiss() }
        let state = MenuState()
        panel.show(search: nil, state: state) { _ in false }
        let window = try #require(panel.window)
        let host = try #require(window.contentView)
        let page = settings(
            in: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        )
        page.present(.shortcuts, state: state)
        panel.show(search: nil, state: state, settings: page) { _ in false }
        window.setContentSize(NSSize(width: 620, height: 360))
        func pin(in view: NSView) -> KeepOpenToggle.Toggle? {
            if let pin = view as? KeepOpenToggle.Toggle { return pin }
            for child in view.subviews {
                if let pin = pin(in: child) { return pin }
            }
            return nil
        }
        for _ in 0..<80 {
            host.layoutSubtreeIfNeeded()
            if let pin = pin(in: host), host.bounds.contains(pin.convert(pin.bounds, to: host)) {
                pin.performClick(nil)
                #expect(panel.keepOpen.on && panel.model?.settings === page)
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("The pin was outside the smallest viewer")
    }

    @Test func keyboardReturnsToFilteredSearchAfterShortcutEntry() throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let panel = viewer()
        defer { panel.dismiss() }
        var state = MenuState()
        state.isDatabaseOpen = true
        let page = settings(in: fixture.context.dataDirectory)
        page.present(.shortcuts, state: state)
        let shortcut = QuickSearchShortcut(
            configured: HotKeyCombo(parsing: "control+option+f"),
            saved: nil,
            save: { _ in Issue.record("Unexpected shortcut change") },
            register: { _ in {} },
            changed: { _, _ in }
        )
        page.quickSearchShortcut = shortcut
        panel.show(search: fixture.panel.search, state: state) { _ in false }
        let model = try #require(panel.model)
        let window = try #require(panel.window)
        model.request.query = "planning"
        model.request.kind = .screen
        let request = model.request
        let items = try [fixture.moment(0), fixture.moment(3)]
        model.accept(SearchResponse(items: items, mode: .keyword), for: request)
        model.move(1)
        model.marks.toggle(at: 1)
        let marked = model.marks.selection
        let focus = model.focus
        panel.openSettings = { [weak panel] in
            panel?.show(search: fixture.panel.search, state: state, settings: page) { _ in false }
        }
        #expect(panel.handle(43, .command))
        #expect(model.settings === page && model.listCovered)
        shortcut.startListening()
        #expect(panel.handle(53))
        #expect(!shortcut.listening && model.settings === page)
        #expect(!panel.handle(126) && !panel.handle(36) && !panel.handle(48))
        #expect(panel.handle(53))
        #expect(panel.window === window && model.settings == nil && model.focus > focus)
        #expect(model.request == request && model.selection == 1 && model.detail == nil)
        #expect(!marked.isEmpty && model.marks.selection == marked)
        #expect(shortcut.active != nil)
        #expect(panel.handle(43, .command))
        panel.keepOpen.on = true
        shortcut.startListening()
        state.isAway = true
        panel.update(state, away: false, search: fixture.panel.search)
        #expect(panel.window == nil && !shortcut.listening && !panel.keepOpen.on)
    }

    @Test func returningFromSettingsKeepsThePausedTimelinePosition() async throws {
        let fixture = try TimelineFixture()
        defer { fixture.clean() }
        let panel = SearchPanelController()
        defer { panel.dismiss() }
        var state = MenuState()
        state.isDatabaseOpen = true
        let model = try #require(panel.prepare(search: fixture.panel.search, state: state))
        let player = TickScript().player(SilentSounds())
        let line = try fixture.speech(0, length: 8)
        model.showTimeline([line], player: player)
        let session = try #require(model.timeline)
        await player.load(items: [line], context: fixture.context) { model.timeline === session }
        player.seek(to: 2)
        player.play()
        try #require(player.playing && player.offset > 0)
        let offset = player.offset
        let page = settings(in: fixture.context.dataDirectory)
        _ = panel.prepare(search: fixture.panel.search, state: state, settings: page)
        #expect(!player.playing && !panel.handle(49))
        _ = panel.prepare(search: fixture.panel.search, state: state)
        #expect(model.timeline === session && player.offset == offset && !player.playing)
    }

    @Test(.timeLimit(.minutes(1))) func settingsKeepTheScrolledListMountedAndInactive() async throws
    {
        let stage = try await PagedStage(hosted: true)
        defer { stage.close() }
        try await stage.settle()
        stage.scroll(to: 300)
        try await stage.settle()
        let offset = stage.offset
        try #require(offset > 0)
        let page = settings(in: stage.fixture.context.dataDirectory)
        page.present(.shortcuts, state: MenuState())
        stage.model.showSettings(page, starting: false)
        stage.window.contentView?.layoutSubtreeIfNeeded()
        try await stage.settle()
        #expect(!stage.rows.canInteract())
        #expect(stage.panel.handle(53))
        stage.window.contentView?.layoutSubtreeIfNeeded()
        try await stage.settle()
        #expect(stage.rows.window === stage.window && stage.rows.canInteract())
        #expect(stage.offset == offset)
    }
}

extension ViewerSettingsTests {
    @Test func coveredTimelineLeavesZoomKeysForSettings() throws {
        let panel = viewer()
        defer { panel.dismiss() }
        let state = MenuState()
        panel.show(search: nil, state: state) { _ in false }
        let window = try #require(panel.window)
        let surface = TimelineZoomSurface.Surface()
        window.contentView?.addSubview(surface)
        var gestures = 0
        surface.gesture = { _ in gestures += 1 }
        let page = settings(
            in: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        )
        page.present(.shortcuts, state: state)
        let keys: [(UInt16, String)] = [
            (24, "="), (24, "+"), (69, "+"), (27, "-"), (78, "-"), (29, "0"), (82, "0"),
        ]
        func press(_ code: UInt16, _ text: String) throws -> Bool {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: code == 24 && text == "+" ? .shift : [],
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: text,
                    charactersIgnoringModifiers: text,
                    isARepeat: false,
                    keyCode: code
                )
            )
            return surface.key(event)
        }
        #expect(try press(24, "="))
        panel.show(search: nil, state: state, settings: page) { _ in false }
        for (code, text) in keys {
            #expect(try !press(code, text))
        }
        #expect(gestures == 1)
        #expect(panel.handle(53))
        #expect(try press(29, "0"))
        #expect(gestures == 2)
    }
}
