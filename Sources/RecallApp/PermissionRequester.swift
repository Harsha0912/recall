import AppKit
import RecallKit

@MainActor
enum PermissionRequester {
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

    static func paneToOpen(stillMissing: [Permission]) -> Permission? {
        stillMissing.first
    }
}
