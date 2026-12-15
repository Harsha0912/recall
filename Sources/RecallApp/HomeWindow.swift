import AppKit
import SwiftUI

@MainActor
final class HomeWindow: NSObject, NSWindowDelegate {
    let today: TodayModel
    private let storage: StorageModel
    private let act: @MainActor (MenuAction) -> Void
    private lazy var window: NSWindow = {
        let view = HomeView(today: today, storage: storage, act: act)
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
        storage: StorageModel,
        act: @escaping @MainActor (MenuAction) -> Void
    ) {
        self.today = today
        self.storage = storage
        self.act = act
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = menu
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        today.refresh()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.mainMenu = nil
        NSApp.setActivationPolicy(.accessory)
    }
}

private struct HomeView: View {
    let today: TodayModel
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
