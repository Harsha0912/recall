import Foundation
import ServiceManagement

/// The real login item, through Apple's `SMAppService.mainApp` (macOS 13+).
///
/// `mainApp` means "the app bundle this program is inside". The `recall`
/// command sits in `Recall.app/Contents/MacOS`, so macOS treats it as part
/// of Recall.app and it changes the same login item as the menu. We checked
/// this on macOS 26: `recall login-item enable` from an installed copy added
/// that copy's Recall.app to the login items.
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

    /// macOS answers `notFound` for an app that never registered, not only
    /// for a program outside an app. We tell the two apart by where this
    /// program runs from, so a fresh install shows "disabled".
    private static var isInsideAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }
}
