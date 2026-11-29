import AppKit
import RecallKit

/// The "Start at login" menu item, with a checkmark when it is on.
/// `MenuModel` puts `.loginItem` in the menu and `StatusItemController`
/// makes it with `LoginItemMenuItem.make()`.
///
/// The item keeps its controller alive through `representedObject`, because
/// a menu item holds its target weakly.
@MainActor
final class LoginItemMenuItem: NSObject, NSMenuItemValidation {
    private let loginItem: LoginItem

    init(loginItem: LoginItem) {
        self.loginItem = loginItem
    }

    static func make(loginItem: LoginItem = .system) -> NSMenuItem {
        let controller = LoginItemMenuItem(loginItem: loginItem)
        let item = NSMenuItem(
            title: "Start at login",
            action: #selector(toggle(_:)),
            keyEquivalent: ""
        )
        item.target = controller
        item.representedObject = controller
        controller.update(item)
        return item
    }

    /// AppKit calls this every time the menu opens, so the checkmark follows
    /// changes made in System Settings or with `recall login-item`.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        update(menuItem)
        return loginItem.status != .notFound
    }

    /// A dash instead of a checkmark means macOS is waiting for approval.
    func update(_ item: NSMenuItem) {
        switch loginItem.status {
        case .enabled: item.state = .on
        case .requiresApproval: item.state = .mixed
        case .disabled, .notFound: item.state = .off
        }
    }

    @objc func toggle(_ sender: NSMenuItem) {
        do {
            try loginItem.setEnabled(!loginItem.isOn)
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Recall could not change Start at login."
            alert.runModal()
        }
        update(sender)
    }
}
