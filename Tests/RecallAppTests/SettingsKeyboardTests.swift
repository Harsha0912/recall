import AppKit
import Testing

@testable import RecallApp

@MainActor
@Suite(.serialized)
struct SettingsKeyboardTests {
    private func settles(
        _ panel: SearchPanelController,
        _ wanted: (NSResponder?) -> Bool
    ) async throws -> Bool {
        var steady = 0
        for _ in 0..<150 {
            steady = wanted(panel.window?.firstResponder) ? steady + 1 : 0
            if steady == 15 { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func theListHasTheKeyboardWhenSettingsOpens(fromSearch: Bool) async throws {
        _ = NSApplication.shared
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        var state = MenuState()
        state.isDatabaseOpen = true
        let panel = SearchPanelController()
        panel.frontmost = { nil }
        panel.restore = { _ in }
        panel.present = {
            $0.alphaValue = 0
            $0.hasShadow = false
            $0.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            $0.orderBack(nil)
        }
        defer { panel.dismiss() }
        if fromSearch {
            panel.show(search: fixture.search, state: state) { _ in true }
            #expect(panel.window?.screen == nil && panel.window?.isKeyWindow == false)
            #expect(try await settles(panel) { ($0 as? NSTextView)?.isFieldEditor == true })
        }
        let settings = SettingsModel(
            dataDirectory: fixture.context.dataDirectory,
            usage: { nil },
            handle: { _ in }
        )
        settings.present(.general, state: state)
        panel.show(search: fixture.search, state: state, settings: settings) { _ in true }
        #expect(
            try await settles(panel) { $0 is NSTableView },
            "\(String(describing: panel.window?.firstResponder))"
        )
    }
}
