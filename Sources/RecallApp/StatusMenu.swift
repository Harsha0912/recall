import AppKit
import RecallCore
import RecallKit

/// The menu under the menu bar icon: what Recall is doing, and the actions.
///
/// The menu bar controls work (pause, call mode, delete recent) adds its
/// items here.
@MainActor
final class StatusMenu: NSObject {
    let menu = NSMenu()

    private let stateItem = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    private let countItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let retryItem = NSMenuItem(title: "Retry", action: nil, keyEquivalent: "")
    private let onRetry: () -> Void
    private let onRequestPermissions: () -> Void

    init(onRetry: @escaping () -> Void, onRequestPermissions: @escaping () -> Void) {
        self.onRetry = onRetry
        self.onRequestPermissions = onRequestPermissions
        super.init()
        build()
    }

    /// Shows one screen text tick. The state line is set from the result
    /// only, so it never flips to "Recording" and back to an error.
    func show(_ report: ScreenTextSource.Report) {
        switch report {
        case .captured(_, let total):
            stateItem.title = "Recording"
            countItem.title = "\(total) moments saved"
        case .paused:
            stateItem.title = "Paused"
        case .needsPermission:
            stateItem.title = "Needs Accessibility permission"
        case .failed(let message):
            stateItem.title = "Error: \(message)"
        }
    }

    func showOpenFailure(_ message: String) {
        stateItem.title = "Could not open: \(message)"
        retryItem.isHidden = false
    }

    private func build() {
        let title = NSMenuItem(
            title: "Recall \(RecallVersion.current)",
            action: nil,
            keyEquivalent: ""
        )
        title.isEnabled = false
        menu.addItem(title)
        stateItem.isEnabled = false
        menu.addItem(stateItem)
        countItem.isEnabled = false
        menu.addItem(countItem)
        retryItem.target = self
        retryItem.action = #selector(retry)
        retryItem.isHidden = true
        menu.addItem(retryItem)

        menu.addItem(.separator())
        addAction("Request permissions…", #selector(requestPermissions))
        addAction("Open Accessibility Settings…", #selector(openAccessibilitySettings))

        menu.addItem(.separator())
        menu.addItem(
            NSMenuItem(
                title: "Quit Recall",
                action: #selector(NSApplication.terminate(_:)),
                keyEquivalent: "q"
            )
        )
    }

    private func addAction(_ title: String, _ action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func retry() {
        retryItem.isHidden = true
        stateItem.title = "Starting…"
        onRetry()
    }

    @objc private func requestPermissions() {
        onRequestPermissions()
    }

    @objc private func openAccessibilitySettings() {
        guard let url = Permission.accessibility.settingsURL else { return }
        NSWorkspace.shared.open(url)
    }
}
