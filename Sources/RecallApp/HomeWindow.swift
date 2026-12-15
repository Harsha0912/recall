import AppKit
import SwiftUI

@MainActor
final class HomeWindow: NSObject, NSWindowDelegate {
    let today: TodayModel
    private let act: @MainActor (MenuAction) -> Void
    private lazy var window: NSWindow = {
        let view = HomeView(today: today, act: act)
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.minSize]
        let window = HomeNSWindow(contentViewController: controller)
        window.title = "Recall"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(NSSize(width: 900, height: 600))
        window.center()
        _ = window.setFrameAutosaveName("RecallHome")
        return window
    }()

    init(today: TodayModel, act: @escaping @MainActor (MenuAction) -> Void) {
        self.today = today
        self.act = act
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        today.refresh()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

private final class HomeNSWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct HomeView: View {
    let today: TodayModel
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
