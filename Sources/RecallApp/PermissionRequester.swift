import AppKit
import RecallKit

/// The "Request permissions…" menu item: asks macOS for each missing
/// permission, then opens System Settings where the first one still missing
/// is switched on.
///
/// macOS shows a dialog only the first time Recall asks for a permission.
/// After that the switch in System Settings is the only way, which is why
/// this always ends by opening the right pane.
@MainActor
enum PermissionRequester {
    /// Returns the permissions that are still missing afterwards.
    @discardableResult
    static func requestMissing() async -> [Permission] {
        for permission in Permissions.current().missing {
            await Permissions.request(permission)
        }
        let stillMissing = Permissions.current().missing
        if let pane = paneToOpen(stillMissing: stillMissing)?.settingsURL {
            NSWorkspace.shared.open(pane)
        }
        return stillMissing
    }

    /// The pane to show: the first permission still missing, if any.
    static func paneToOpen(stillMissing: [Permission]) -> Permission? {
        stillMissing.first
    }
}
