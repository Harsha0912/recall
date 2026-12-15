import AppKit
import SwiftUI

@MainActor
final class HomeWindow: NSObject, NSWindowDelegate {
    let today: TodayModel
    private let claude: ClaudeModel
    private let storage: StorageModel
    private let act: @MainActor (MenuAction) -> Void
    private lazy var window: NSWindow = {
        let view = HomeView(today: today, claude: claude, storage: storage, act: act)
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: controller)
        window.title = "Recall"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(NSSize(width: 900, height: 600))
        window.center()
        _ = window.setFrameAutosaveName("RecallHome")
        return window
    }()

    init(
        today: TodayModel,
        claude: ClaudeModel,
        storage: StorageModel,
        act: @escaping @MainActor (MenuAction) -> Void
    ) {
        self.today = today
        self.claude = claude
        self.storage = storage
        self.act = act
    }

    func show() {
        NSApp.mainMenu = Self.mainMenu()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        today.refresh()
    }

    func windowWillClose(_ notification: Notification) {
        RunLoopCall.soon {
            MainActor.assumeIsolated {
                NSApp.mainMenu = nil
                NSApp.setActivationPolicy(.accessory)
            }
        }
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

private struct HomeView: View {
    let today: TodayModel
    let claude: ClaudeModel
    let storage: StorageModel
    let act: @MainActor (MenuAction) -> Void
    @State private var page: HomePage? = .today

    var body: some View {
        NavigationSplitView {
            List(HomePage.allCases, selection: $page) { item in
                Label(item.title, systemImage: item.systemImage)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 190)
        } detail: {
            switch page ?? .today {
            case .today: TodayView(model: today, act: act)
            case .search: SearchLauncher(openSearch: { act(.openSearchPage) })
            case .claude: ClaudeView(model: claude, state: today.state, act: act)
            case .storage: StorageView(model: storage, state: today.state, act: act)
            }
        }
        .frame(minWidth: 720, minHeight: 460)
        .onChange(of: page) { _, selected in
            if selected == .search { act(.openSearchPage) }
        }
    }
}

private struct SearchLauncher: View {
    let openSearch: @MainActor () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Search your history", systemImage: "magnifyingglass")
        } description: {
            Text("Search opens in its own panel. The Recall menu and your shortcut open it too.")
        } actions: {
            Button("Open Search") { openSearch() }
                .buttonStyle(.borderedProminent)
        }
    }
}
