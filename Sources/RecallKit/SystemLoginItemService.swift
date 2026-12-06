import Foundation
import ServiceManagement

public struct SystemLoginItemService: LoginItemService {
    public init() {}

    public func status() -> LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .notRegistered: .disabled
        case .requiresApproval: .requiresApproval
        case .notFound: Self.isInsideAppBundle ? .disabled : .notFound
        @unknown default: .notFound
        }
    }

    public func register() throws {
        try SMAppService.mainApp.register()
    }

    public func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    public func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static var isInsideAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }
}
