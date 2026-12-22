import AppKit
import RecallKit

extension Permission {
    static var requestable: [Permission] {
        requestable(omittingMicrophone: VerificationLaunch.current?.omitsMicrophone != false)
    }

    static func requestable(omittingMicrophone: Bool) -> [Permission] {
        allCases.filter { !omittingMicrophone || $0 != .microphone }
    }
}

@MainActor
enum PermissionRequester {
    @discardableResult
    static func requestMissing(
        permissions: [Permission] = Permission.requestable,
        check: () -> PermissionReport = Permissions.current,
        ask: @MainActor (Permission) async -> Void = { await Permissions.request($0) },
        openSettings: (URL) -> Void = { NSWorkspace.shared.open($0) },
        guide: @MainActor (Permission) -> Void = { PermissionGuide.shared.open($0) }
    ) async -> [Permission] {
        for permission in check().missing
        where permissions.contains(permission) && !PermissionGuide.guided.contains(permission) {
            await ask(permission)
        }
        let stillMissing = check().missing.filter { permissions.contains($0) }
        if let permission = paneToOpen(stillMissing: stillMissing) {
            if PermissionGuide.guided.contains(permission) {
                guide(permission)
            } else if let pane = permission.settingsURL {
                openSettings(pane)
            }
        }
        return stillMissing
    }

    static func paneToOpen(stillMissing: [Permission]) -> Permission? {
        stillMissing.first
    }
}
