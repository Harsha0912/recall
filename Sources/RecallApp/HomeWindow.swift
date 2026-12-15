import AppKit
import SwiftUI

@MainActor
final class HomeWindow: NSObject, NSWindowDelegate {
    private let today: TodayModel
    private let claude: ClaudeModel
    private let openSearch: @MainActor () -> Void
    private lazy var window: NSWindow = {
        let view = HomeView(today: today, claude: claude, openSearch: openSearch)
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
    private lazy var menu = HomeMenu.make()

    init(
        today: TodayModel,
        claude: ClaudeModel,
        openSearch: @escaping @MainActor () -> Void
    ) {
        self.today = today
        self.claude = claude
        self.openSearch = openSearch
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = menu
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        today.refresh()
        claude.refresh()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.mainMenu = nil
        NSApp.setActivationPolicy(.accessory)
    }
}

private struct HomeView: View {
    let today: TodayModel
    let claude: ClaudeModel
    let openSearch: @MainActor () -> Void
    @State private var page: HomePage? = .today

    var body: some View {
        NavigationSplitView {
            List(HomePage.allCases, selection: $page) { item in
                Label(item.title, systemImage: item.systemImage)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 190)
        } detail: {
            switch page ?? .today {
            case .today: TodayView(model: today)
            case .search: SearchLauncher(openSearch: openSearch)
            case .claude: ClaudeView(model: claude)
            }
        }
        .frame(minWidth: 720, minHeight: 460)
        .onChange(of: page) { _, selected in
            if selected == .search { openSearch() }
            if selected == .claude { claude.refresh() }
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
