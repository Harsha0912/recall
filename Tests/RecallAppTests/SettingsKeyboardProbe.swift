import AppKit
import RecallKit
import Testing

@testable import RecallApp

@MainActor
@Suite(.serialized)
struct SettingsKeyboardProbe {
    private func always(_ type: AnyClass, _ name: String) {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        class_replaceMethod(type, NSSelectorFromString(name), imp_implementationWithBlock(yes), "B@:")
    }

    private func name(_ responder: NSResponder?) -> String {
        guard let responder else { return "nil" }
        let label = (responder as? NSView)?.accessibilityLabel() ?? ""
        return String(describing: type(of: responder)).prefix(50) + (responder is NSTableView ? " LIST" : "") + " " + label
    }

    @Test func keyboard() async throws {
        _ = NSApplication.shared
        let mode = ProcessInfo.processInfo.environment["PRETEND"] ?? ""
        let wait = Int(ProcessInfo.processInfo.environment["WAIT"] ?? "") ?? 900
        if mode.contains("key") { always(NSWindow.self, "isKeyWindow") }
        if mode.contains("main") { always(NSWindow.self, "isMainWindow") }
        if mode.contains("active") { always(NSApplication.self, "isActive") }
        let fixture = try PanelSearchFixture()
        defer { fixture.clean() }
        var state = MenuState()
        state.isDatabaseOpen = true
        for way in ["search", "search"] {
            let panel = SearchPanelController()
            panel.frontmost = { nil }
            panel.restore = { _ in }
            let model = SettingsModel(
                dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                usage: { nil }, handle: { _ in })
            model.present(.general, state: MenuState())
            if way == "search" {
                panel.show(search: fixture.search, state: state) { _ in true }
                panel.keepOpen.on = true
                try await Task.sleep(for: .milliseconds(wait))
            }
            let before = name(panel.window?.firstResponder)
            panel.show(search: fixture.search, state: state, settings: model) { _ in true }
            panel.keepOpen.on = true
            var seen: [String] = []
            for _ in 0..<40 {
                let now = name(panel.window?.firstResponder)
                if seen.last != now { seen.append(now) }
                try await Task.sleep(for: .milliseconds(40))
            }
            print("PROBE [\(mode)] wait \(wait) key \(panel.window?.isKeyWindow ?? false) active \(NSApp.isActive) way \(way) before \(before) seen \(seen)")
            panel.dismiss()
        }
    }
}
