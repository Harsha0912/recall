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

    init(onAction: @escaping (MenuAction) -> Void) {
        self.onAction = onAction
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        show(state)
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

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        actions = []
        for entry in MenuModel.entries(for: state) {
            menu.addItem(makeItem(entry))
        }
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

@MainActor
enum StatusIconImage {
    static func make(_ icon: StatusIconModel) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        guard
            let main = NSImage(
                systemSymbolName: icon.symbolName,
                accessibilityDescription: icon.tooltip
            )?.withSymbolConfiguration(config)
        else { return nil }
        guard icon.showsCallMark,
            let mark = NSImage(
                systemSymbolName: StatusIconModel.callMarkSymbol,
                accessibilityDescription: nil
            )?.withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        else {
            main.isTemplate = true
            return main
        }
        let gap: CGFloat = 1
        let size = NSSize(
            width: main.size.width + gap + mark.size.width,
            height: max(main.size.height, mark.size.height)
        )
        let combined = NSImage(size: size, flipped: false) { _ in
            main.draw(in: NSRect(origin: .zero, size: main.size))
            let markOrigin = NSPoint(x: main.size.width + gap, y: size.height - mark.size.height)
            mark.draw(in: NSRect(origin: markOrigin, size: mark.size))
            return true
        }
        combined.isTemplate = true
        combined.accessibilityDescription = icon.tooltip
        return combined
    }
}
