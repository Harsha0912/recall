import AppKit

@MainActor
enum AskedWindow {
    static func show(
        _ window: NSWindow,
        comeForward: @MainActor () -> Void = { Self.comeForward() }
    ) {
        comeForward()
        window.makeKeyAndOrderFront(nil)
    }

    static func showQuietly(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    static func comeForward() {
        NSApp.activate(ignoringOtherApps: true)
    }
}
