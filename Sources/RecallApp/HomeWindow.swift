import AppKit
import SwiftUI

@MainActor
@Observable
final class HomeModel {
    var state = MenuState()
}

@MainActor
final class HomeWindow: NSObject, NSWindowDelegate {
    private let model = HomeModel()
    private let act: (MenuAction) -> Void
    private lazy var window: NSWindow = {
        let view = HomeView(model: model, act: act)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Recall"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("RecallHome")
        return window
    }()

    init(act: @escaping (MenuAction) -> Void) {
        self.act = act
    }

    func update(_ state: MenuState) {
        model.state = state
    }

    func show() {
        if NSApp.mainMenu == nil { NSApp.mainMenu = Self.mainMenu() }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
    }

    func bringForwardIfOpen() -> Bool {
        guard window.isVisible || window.isMiniaturized else { return false }
        show()
        return true
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    private static func mainMenu() -> NSMenu {
        let app = NSMenu(title: "Recall")
        app.addItem(
            withTitle: "Quit Recall",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        let window = NSMenu(title: "Window")
        window.addItem(
            withTitle: "Close",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        window.addItem(
            withTitle: "Minimize",
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        let menu = NSMenu()
        for submenu in [app, window] {
            menu.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "").submenu = submenu
        }
        return menu
    }
}
