import AppKit
import RecallCore

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let onAction: (MenuAction) -> Void
    private var state = MenuState()
    private var lastIcon: StatusIconModel?
    private var actions: [MenuAction] = []
    private var watchedWindow: NSWindow?
    private var occlusionWatch: NSObjectProtocol?
    var onShownChange: (Bool) -> Void = { _ in }
    var claudeLine: () -> String? = { nil }

    init(onAction: @escaping (MenuAction) -> Void) {
        self.onAction = onAction
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.setAccessibilityTitle("Recall")
        show(state)
    }

    var isShown: Bool {
        guard item.isVisible, let window = item.button?.window else { return false }
        return MenuBarItemPlace.isShown(
            windowVisible: window.isVisible,
            occlusionVisible: window.occlusionState.contains(.visible),
            frame: window.frame,
            screens: NSScreen.screens.map(\.frame)
        )
    }

    func watchWhetherShown() {
        guard let window = item.button?.window, window !== watchedWindow else { return }
        if let occlusionWatch {
            NotificationCenter.default.removeObserver(occlusionWatch)
        }
        watchedWindow = window
        occlusionWatch = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onShownChange(self.isShown)
            }
        }
    }

    func show(_ newState: MenuState) {
        state = newState
        let icon = StatusIconModel(state: newState)
        guard icon != lastIcon, let button = item.button else { return }
        lastIcon = icon
        button.image = StatusIconImage.make(icon)
        button.toolTip = icon.tooltip
        button.setAccessibilityLabel(icon.tooltip)
    }

    func flash() {
        item.button?.highlight(true)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.item.button?.highlight(false)
        }
    }

    func present(in window: NSWindow) {
        guard let view = window.contentView, window.isKeyWindow else { return }
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 16, y: view.isFlipped ? view.bounds.height - 38 : 38),
            in: view
        )
    }

    func cancelMenu() {
        menu.cancelTracking()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        actions = []
        var shown = state
        shown.claudeLine = claudeLine()
        shown.frontApp = Self.frontApp()
        for entry in MenuModel.entries(for: shown) {
            menu.addItem(makeItem(entry))
        }
    }

    private static func frontApp() -> FrontApp? {
        guard let app = NSWorkspace.shared.frontmostApplication,
            let bundleID = app.bundleIdentifier, bundleID != Bundle.main.bundleIdentifier
        else { return nil }
        return FrontApp(name: app.localizedName ?? bundleID, bundleID: bundleID)
    }

    private func makeItem(_ entry: MenuEntry) -> NSMenuItem {
        switch entry {
        case .separator:
            return .separator()
        case .loginItem:
            return LoginItemMenuItem.make()
        case .submenu(let title, let entries):
            let submenu = NSMenu(title: title)
            submenu.autoenablesItems = false
            for entry in entries {
                submenu.addItem(makeItem(entry))
            }
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            parent.submenu = submenu
            parent.isEnabled = submenu.items.contains { $0.isEnabled }
            return parent
        case .info(let text):
            let line = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            line.isEnabled = false
            return line
        case .button(let button):
            let line = NSMenuItem(
                title: button.title,
                action: #selector(clicked),
                keyEquivalent: ""
            )
            line.target = self
            line.tag = actions.count
            line.state = button.isChecked ? .on : .off
            line.isEnabled = button.isEnabled
            if let shortcut = button.shortcut {
                line.keyEquivalent = shortcut.key.lowercased()
                line.keyEquivalentModifierMask = Self.modifiers(of: shortcut)
            }
            actions.append(button.action)
            return line
        }
    }

    @objc private func clicked(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag) else { return }
        onAction(actions[sender.tag])
    }

    private static func modifiers(of combo: HotKeyCombo) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if combo.control { flags.insert(.control) }
        if combo.option { flags.insert(.option) }
        if combo.command { flags.insert(.command) }
        if combo.shift { flags.insert(.shift) }
        return flags
    }
}
