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
        AskedWindow.comeForward()
        return show(confirmationAlert(minutes: minutes))
    }

    static func confirmationAlert(minutes: Int) -> NSAlert {
        let span =
            switch minutes {
            case 60: "hour"
            case RecentDuration.minutesPerDay: "24 hours"
            default: RecentDuration.phrase(minutes: minutes)
            }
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
        return alert
    }

    static func showResult(_ text: String, failed: Bool) {
        show(resultAlert(text, failed: failed))
    }

    static func resultAlert(_ text: String, failed: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = failed ? .critical : .informational
        alert.messageText = failed ? "Recall could not delete everything" : "Deletion result"
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        return alert
    }

    static func showControlProblem(_ error: any Error) {
        show(controlProblemAlert(error))
    }

    static func controlProblemAlert(_ error: any Error) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Recall could not save that change"
        alert.informativeText =
            "Try again. The Recall menu shows whether Recall is recording.\n\n\(error)"
        alert.addButton(withTitle: "OK")
        return alert
    }

    @discardableResult
    private static func show(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }
}
