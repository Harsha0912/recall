import AppKit

@MainActor
enum DriveDialogs {
    static func askToDeleteCopies() -> Bool? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Also delete the copies on Google Drive?"
        alert.informativeText =
            "Recall signs out of Google Drive and stops backing up. "
            + "The copies it already made stay on Google Drive unless you delete them. "
            + "Deleting them cannot be undone."
        alert.addButton(withTitle: "Keep copies")
        let delete = alert.addButton(withTitle: "Delete copies")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return false
        case .alertSecondButtonReturn: return true
        default: return nil
        }
    }

    static func showProblem(_ title: String, _ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = "\(error)"
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}
