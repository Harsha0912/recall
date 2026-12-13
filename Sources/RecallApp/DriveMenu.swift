import Foundation
import RecallKit

enum DriveAction: Equatable {
    case connect
    case sync
    case space
    case restore
    case disconnect
    case pause
    case resume
    case cancel
    case cleanup
}

struct DriveMenu: Equatable {
    var enabled = false
    var paused = false
    var freeSpace = false
    var busy = false
    var cleanupOnHold = false
    var detail: String?

    func entry(available: Bool) -> MenuEntry {
        func action(_ title: String, _ kind: DriveAction, checked: Bool = false) -> MenuEntry {
            .button(
                MenuButton(
                    title: title,
                    action: .drive(kind),
                    isChecked: checked,
                    isEnabled: available
                )
            )
        }
        var items: [MenuEntry] = []
        if let detail { items.append(.info(detail)) }
        if busy {
            items.append(action("Cancel", .cancel))
        } else if enabled {
            if paused {
                items.append(action("Resume sync", .resume))
            } else {
                items.append(action("Sync now", .sync))
                items.append(action("Save space on this Mac…", .space, checked: freeSpace))
                items.append(action("Restore all to this Mac…", .restore))
                items.append(action("Pause sync", .pause))
            }
            items.append(.separator)
            items.append(action("Sign in again…", .connect))
            items.append(action("Restore and disconnect…", .disconnect))
        } else {
            if cleanupOnHold {
                items.append(action("Resume local media cleanup…", .cleanup))
            } else if detail == nil {
                return action("Connect Google Drive…", .connect)
            }
            items.append(action("Connect Google Drive…", .connect))
        }
        return .submenu("Google Drive", items)
    }
}
