import AppKit
import RecallKit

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

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        update(menuItem)
        return loginItem.status != .notFound
    }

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
