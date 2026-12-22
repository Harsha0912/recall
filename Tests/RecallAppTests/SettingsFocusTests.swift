import AppKit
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
        _ wanted: (NSResponder?) -> Bool
    ) async throws -> Bool {
        var steady = 0
        for _ in 0..<200 {
            steady = wanted(panel.window?.firstResponder) ? steady + 1 : 0
            if steady == 25 { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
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
                #expect(try await settles(panel, isField), "search")
            }
            let model = settings()
            panel.show(search: fixture.search, state: state, settings: model) { _ in true }
            panel.keepOpen.on = true
            #expect(
                try await settles(panel) { $0 is NSTableView },
                "from search \(fromSearch): \(String(describing: panel.window?.firstResponder))"
            )
            model.focusSearch()
            #expect(try await settles(panel, isField), "Command-F")
            model.query = "mic"
            model.query = ""
            #expect(try await settles(panel, isField), "clearing the search")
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
        #expect(try await settles(panel) { $0 is NSTableView })
        model.query = "hotkey"
        model.openMatch()
        #expect(model.section == .shortcuts)
        model.focusSearch()
        #expect(try await settles(panel, isField))
        let window = try #require(panel.window)
        let field = try #require((window.firstResponder as? NSTextView)?.delegate as? NSTextField)
        shortcut.startListening()
        let left = try await settles(panel) { !isField($0) }
        #expect(left)
        #expect(shortcut.listening && !model.isTyping)
        #expect(window.makeFirstResponder(field))
        #expect(try await settles(panel, isField))
        #expect(!shortcut.listening && model.isTyping)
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
            for _ in 0..<100 where steady < 10 {
                window.contentView?.layoutSubtreeIfNeeded()
                if let anchor = anchor(in: window.contentView), anchor.mark == model.mark,
                    anchor.mark?.isInView == true,
                    let scroll = anchor.enclosingScrollView, let page = scroll.documentView
                {
                    let place = anchor.convert(anchor.bounds, to: page)
                    let seen = scroll.documentVisibleRect.insetBy(dx: -1, dy: -1)
                    steady = seen.contains(place) && place.height > 10 ? steady + 1 : 0
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(steady == 10, "\(item.title) is out of view")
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
        for _ in 0..<100 {
            window.contentView?.layoutSubtreeIfNeeded()
            if let list = scrollers(in: window.contentView)
                .first(where: { $0.documentView is NSTableView }),
                let table = list.documentView as? NSTableView,
                table.numberOfRows >= SettingsSection.allCases.count
            {
                spare = list.contentView.bounds.height - table.frame.height
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(spare >= 0, "The list is \(-spare) points too tall")
    }
}
