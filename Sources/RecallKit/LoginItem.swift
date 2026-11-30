import Foundation

public enum LoginItemStatus: String, Sendable, Equatable {
    case enabled
    case disabled
    case requiresApproval = "requires-approval"
    case notFound = "not-found"
}

public protocol LoginItemService: Sendable {
    func status() -> LoginItemStatus
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

public struct LoginItem: Sendable {
    public let service: any LoginItemService

    public init(service: any LoginItemService) {
        self.service = service
    }

    public static let system = LoginItem(service: SystemLoginItemService())

    public var status: LoginItemStatus {
        service.status()
    }

    public var isOn: Bool {
        status == .enabled || status == .requiresApproval
    }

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
