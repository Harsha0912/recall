import AppKit
import Testing

@testable import RecallApp

@MainActor
private final class OrderedWindow: NSWindow {
    var shown: () -> Void = {}
    override func makeKeyAndOrderFront(_ sender: Any?) { shown() }
}

@MainActor
struct AskedWindowTests {
    @Test func recallComesForwardBeforeTheWindowSomeoneAskedFor() {
        var steps: [String] = []
        let window = OrderedWindow(
            contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.shown = { steps.append("window") }
        AskedWindow.show(window) { steps.append("app") }
        #expect(steps == ["app", "window"])
        #expect(!window.isVisible)
    }

    @Test func thePanelComesForwardOnlyWhenSomeoneAskedForIt() throws {
        let panel = SearchPanelController()
        var asked = 0
        var quiet = 0
        panel.present = { _ in asked += 1 }
        panel.presentQuietly = { _ in quiet += 1 }
        defer { panel.dismiss() }
        panel.show(search: nil, state: MenuState(), asked: false) { _ in false }
        panel.show(search: nil, state: MenuState(), asked: false) { _ in false }
        #expect(asked == 0 && quiet == 2)
        panel.show(search: nil, state: MenuState()) { _ in false }
        #expect(asked == 1 && quiet == 2)
    }
}
