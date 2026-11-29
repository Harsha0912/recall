import AppKit

/// The two alerts around "Delete last N minutes…": one to confirm, and one
/// to say what was removed.
///
/// Deleting cannot be undone, so the menu never deletes on a single click.
@MainActor
enum DeleteDialogs {
    /// Asks before deleting. Returns true only when the user clicks Delete.
    static func confirm(minutes: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete the last \(minutes) minutes?"
        alert.informativeText =
            "Recall deletes the screen text, transcripts, audio and video it saved "
            + "in the last \(minutes) minutes. A recording that only partly falls in "
            + "that time is deleted whole. This cannot be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        return show(alert) == .alertFirstButtonReturn
    }

    /// Says what was deleted, or why it failed.
    static func showResult(_ text: String, failed: Bool) {
        let alert = NSAlert()
        alert.alertStyle = failed ? .critical : .informational
        alert.messageText = failed ? "Recall could not delete everything" : "Deleted"
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        show(alert)
    }

    /// A menu bar app is never the front app, so its alert would open behind
    /// other windows. Bringing Recall forward first puts the alert on top.
    @discardableResult
    private static func show(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }
}
