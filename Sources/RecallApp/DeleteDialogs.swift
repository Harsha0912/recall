import AppKit
import RecallKit

@MainActor
enum DeleteDialogs {
    static func confirm(
        minutes: Int,
        isCurrent: () -> Bool,
        ask: @MainActor (Int) -> NSApplication.ModalResponse = prompt
    ) -> Bool {
        isCurrent() && ask(minutes) == .alertSecondButtonReturn && isCurrent()
    }

    private static func prompt(minutes: Int) -> NSApplication.ModalResponse {
        let span = RecentDuration.phrase(minutes: minutes)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete the last \(span)?"
        alert.informativeText =
            "Recall deletes the screen text, pins, transcripts, audio and video it saved "
            + "in the last \(span). A recording that only partly falls in "
            + "that time is deleted whole. This cannot be undone."
        alert.addButton(withTitle: "Cancel")
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        return show(alert)
    }

    static func showResult(_ text: String, failed: Bool) {
        let alert = NSAlert()
        alert.alertStyle = failed ? .critical : .informational
        alert.messageText = failed ? "Recall could not delete everything" : "Deletion result"
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        show(alert)
    }

    @discardableResult
    private static func show(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }
}
