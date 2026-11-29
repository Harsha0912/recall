import Foundation

/// Where "Start at login" stands.
public enum LoginItemStatus: String, Sendable, Equatable {
    /// Recall opens when you log in.
    case enabled
    /// Recall does not open at login.
    case disabled
    /// Recall asked to open at login, but you must allow it in System
    /// Settings > General > Login Items first.
    case requiresApproval = "requires-approval"
    /// macOS cannot tie the request to an app, for example when the program
    /// asking is not inside Recall.app.
    case notFound = "not-found"
}

/// The three things macOS can do with a login item. The real one is
/// `SystemLoginItemService`; tests pass a fake so they never change the
/// login items of the Mac running them.
public protocol LoginItemService: Sendable {
    func status() -> LoginItemStatus
    func register() throws
    func unregister() throws
    /// Opens System Settings > General > Login Items.
    func openSystemSettings()
}

/// Turns "Start at login" on and off. The menu item and
/// `recall login-item` both go through this.
public struct LoginItem: Sendable {
    public let service: any LoginItemService

    public init(service: any LoginItemService) {
        self.service = service
    }

    /// The login item of the Recall.app this program runs from.
    public static let system = LoginItem(service: SystemLoginItemService())

    public var status: LoginItemStatus {
        service.status()
    }

    public var isOn: Bool {
        status == .enabled || status == .requiresApproval
    }

    /// Turns "Start at login" on or off and returns where it ends up.
    ///
    /// Asking twice for the same state does nothing, because macOS throws
    /// an error when you unregister an item that is not registered. When
    /// macOS needs the user's approval, this opens the Login Items page so
    /// the user sees the switch to flip.
    @discardableResult
    public func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
        if enabled, !isOn {
            try service.register()
        } else if !enabled, isOn {
            try service.unregister()
        }
        let after = status
        if after == .requiresApproval {
            service.openSystemSettings()
        }
        return after
    }

    /// One line for the menu, the CLI and the onboarding window.
    public static func describe(_ status: LoginItemStatus) -> String {
        switch status {
        case .enabled:
            "Recall starts when you log in."
        case .disabled:
            "Recall does not start when you log in."
        case .requiresApproval:
            "Waiting for your approval: turn on Recall in System Settings > General > Login Items."
        case .notFound:
            "macOS cannot find Recall.app for this program. Run the recall inside Recall.app."
        }
    }
}
