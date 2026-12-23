import AppKit
import RecallProcessTestSupport
import Testing

@testable import RecallApp
@testable import RecallCore

@MainActor
struct SettingsFocusTests {
    private func settings() -> SettingsModel {
        let model = SettingsModel(
            dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString
            ),
            usage: { nil },
            handle: { _ in }
        )
        model.present(.first, state: MenuState())
        return model
    }

    private func hiddenPanel() -> SearchPanelController {
        let panel = SearchPanelController()
        panel.frontmost = { nil }
        panel.restore = { _ in }
        panel.present = {
            $0.alphaValue = 0
            $0.hasShadow = false
            $0.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            $0.orderBack(nil)
        }
        return panel
    }

    private func settles(
        _ panel: SearchPanelController,
        _ what: String,
        line: UInt = #line,
        _ wanted: (NSResponder?) -> Bool
    ) async throws {
        var steady = 0
        try await waitUntil(what, line: line) {
            steady = wanted(panel.window?.firstResponder) ? steady + 1 : 0
            return steady == 50
        }
    }

    private func isField(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextView)?.isFieldEditor == true
    }

    @Test func theListHasTheKeyboardHoweverSettingsWasOpened() async throws {
        _ = NSApplication.shared
        for fromSearch in [true, false] {
            let fixture = try PanelSearchFixture()
            defer { fixture.clean() }
            var state = MenuState()
            state.isDatabaseOpen = true
            let panel = hiddenPanel()
            panel.keepOpen.on = true
            defer { panel.dismiss() }
            if fromSearch {
                panel.show(search: fixture.search, state: state) { _ in true }
                panel.keepOpen.on = true
                try await settles(panel, "the search field to have the keyboard, search", isField)
            }
            let model = settings()
            panel.show(search: fixture.search, state: state, settings: model) { _ in true }
            panel.keepOpen.on = true
            try await settles(panel, "the list to have the keyboard, from search \(fromSearch)") {
                $0 is NSTableView
            }
            model.focusSearch()
            try await settles(panel, "the search field to have the keyboard, Command-F", isField)
            model.query = "mic"
            model.query = ""
            try await settles(
                panel,
                "the search field to have the keyboard, clearing the search",
                isField
            )
        }
    }

    @Test func recordingAShortcutTakesTheKeyboardFromTheSearchFieldAndAClickGivesItBack()
        async throws
    {
        _ = NSApplication.shared
        let panel = hiddenPanel()
        let model = settings()
        let shortcut = QuickSearchShortcut(
            configured: HotKeyCombo(parsing: "option+f"),
            saved: nil,
            save: { _ in Issue.record("Unexpected shortcut change") },
            register: { _ in {} },
            changed: { _, _ in }
        )
        model.quickSearchShortcut = shortcut
        panel.show(search: nil, state: MenuState(), settings: model) { _ in false }
        panel.keepOpen.on = true
        defer { panel.dismiss() }
        try await settles(panel, "the list to have the keyboard") { $0 is NSTableView }
        model.query = "hotkey"
        model.openMatch()
        #expect(model.section == .shortcuts)
        model.focusSearch()
        try await settles(panel, "the search field to have the keyboard", isField)
        let window = try #require(panel.window)
        let field = try #require((window.firstResponder as? NSTextView)?.delegate as? NSTextField)
        shortcut.startListening()
        try await settles(panel, "the search field to lose the keyboard") { !isField($0) }
        #expect(shortcut.listening && !model.isTyping)
        #expect(window.makeFirstResponder(field))
        try await settles(panel, "the search field to have the keyboard", isField)
        #expect(!shortcut.listening && model.isTyping)
    }

    private func searchBox(in view: NSView?) -> NSRect? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable {
            let frame = field.convert(field.bounds, to: nil)
            return NSRect(
                x: frame.minX,
                y: frame.midY - PanelMetrics.control / 2,
                width: frame.width,
                height: PanelMetrics.control
            )
        }
        for child in view.subviews {
            if let found = searchBox(in: child) { return found }
        }
        return nil
    }

    @Test func theWholeSearchFieldTakesClicks() async throws {
        _ = NSApplication.shared
        let panel = hiddenPanel()
        let model = settings()
        panel.show(search: nil, state: MenuState(), settings: model) { _ in false }
        panel.keepOpen.on = true
        defer { panel.dismiss() }
        try await settles(panel, "the list to have the keyboard") { $0 is NSTableView }
        let content = try #require(panel.window?.contentView)
        let list = try #require(
            scrollers(in: content).first { $0.documentView is NSTableView }
        )
        let box = try #require(searchBox(in: content))
        for y in stride(from: box.minY + 0.5, to: box.maxY, by: 1) {
            let place = NSPoint(x: box.midX, y: y)
            let hit = try #require(
                content.hitTest(content.superview?.convert(place, from: nil) ?? place)
            )
            #expect(!hit.isDescendant(of: list), "\(y - box.minY) points above the bottom edge")
        }
    }

    @Test func leavingRemoteMCPThroughAResultKeepsTheKeyboardInTheSearchField() async throws {
        _ = NSApplication.shared
        for onPage in [false, true] {
            let panel = hiddenPanel()
            let model = settings()
            let remote = RemoteAccess(
                directory: FileManager.default.temporaryDirectory.appendingPathComponent(
                    UUID().uuidString
                ),
                proposedHost: { "desk.example.ts.net" }
            )
            remote.update(suspended: false, images: false)
            model.remote = remote
            panel.show(search: nil, state: MenuState(), settings: model) { _ in false }
            panel.keepOpen.on = true
            defer { panel.dismiss() }
            try await settles(panel, "the list to have the keyboard") { $0 is NSTableView }
            if onPage {
                model.openRemote()
                try await settles(panel, "the list to lose the keyboard") { !($0 is NSTableView) }
            }
            let before = panel.window
            model.focusSearch()
            try await settles(
                panel,
                "the search field to have the keyboard, on the page: \(onPage)",
                isField
            )
            model.query = "open at login"
            #expect(panel.handle(36))
            #expect(model.section == .general && model.page == nil)
            #expect((panel.window !== before) == onPage)
            try await settles(
                panel,
                "the search field to have the keyboard, from the page: \(onPage)",
                isField
            )
            #expect(model.isTyping && model.query == "open at login")
        }
    }

    private func scrollers(in view: NSView?) -> [NSScrollView] {
        guard let view else { return [] }
        return ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollers)
    }

    @Test func aFoundSettingIsInViewEvenFarDownItsPage() async throws {
        _ = NSApplication.shared
        let panel = hiddenPanel()
        let model = settings()
        model.state.screenImagesOffered = true
        panel.show(search: nil, state: model.state, settings: model) { _ in false }
        panel.keepOpen.on = true
        defer { panel.dismiss() }
        let window = try #require(panel.window)
        window.setContentSize(PanelPlaces.least)
        func anchor(in view: NSView?) -> BringIntoView.Anchor? {
            guard let view else { return nil }
            if let found = view as? BringIntoView.Anchor { return found }
            for child in view.subviews {
                if let found = anchor(in: child) { return found }
            }
            return nil
        }
        for (query, item) in [
            ("address", SettingsItem.unreadAddress), ("save instructions", .agentInstructions),
            ("address", .unreadAddress), ("save screen video", .screenVideo),
        ] {
            model.query = query
            #expect(model.matches.first == item)
            model.openMatch()
            var steady = 0
            try await waitUntil("\(item.title) to be in view") {
                window.contentView?.layoutSubtreeIfNeeded()
                if let anchor = anchor(in: window.contentView), anchor.mark == model.mark,
                    anchor.mark?.isInView == true,
                    let scroll = anchor.enclosingScrollView, let page = scroll.documentView
                {
                    let place = anchor.convert(anchor.bounds, to: page)
                    let seen = scroll.documentVisibleRect.insetBy(dx: -1, dy: -1)
                    steady = seen.contains(place) && place.height > 10 ? steady + 1 : 0
                }
                return steady == 20
            }
        }
    }

    @Test func everySectionFitsAtTheUsualSize() async throws {
        _ = NSApplication.shared
        let panel = hiddenPanel()
        let model = settings()
        panel.show(search: nil, state: MenuState(), settings: model) { _ in false }
        panel.keepOpen.on = true
        defer { panel.dismiss() }
        let window = try #require(panel.window)
        window.setContentSize(NSSize(width: 720, height: 490))
        var spare: CGFloat = -1_000
        func measure() -> Bool {
            window.contentView?.layoutSubtreeIfNeeded()
            guard
                let list = scrollers(in: window.contentView)
                    .first(where: { $0.documentView is NSTableView }),
                let table = list.documentView as? NSTableView,
                table.numberOfRows >= SettingsSection.allCases.count
            else { return false }
            spare = list.contentView.bounds.height - table.frame.height
            return true
        }
        try await waitUntil("every section to be in the list") { measure() }
        for _ in 0..<100 {
            _ = measure()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(spare >= 0, "The list is \(-spare) points too tall")
    }
}
