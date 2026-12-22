import AppKit
import RecallKit

@MainActor
enum DeleteDialogs {
    static func confirm(
        minutes: Int,
        calls: Int? = 0,
        isCurrent: () -> Bool,
        ask: (@MainActor (Int) -> NSApplication.ModalResponse)? = nil
    ) -> Bool {
        guard isCurrent() else { return false }
        let answer = ask?(minutes) ?? show(confirmationAlert(minutes: minutes, calls: calls))
        return answer == .alertSecondButtonReturn && isCurrent()
    }

    static func notesWarning(calls: Int?) -> String {
        switch calls {
        case 0: ""
        case 1: "This also deletes your notes from 1 call. "
        case let calls?: "This also deletes your notes from \(calls) calls. "
        case nil: "This also deletes your notes from any call in that time. "
        }
    }

    static func confirmationAlert(minutes: Int, calls: Int? = 0) -> NSAlert {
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
            + "that time is deleted whole. \(notesWarning(calls: calls))"
            + "\(RecentDeleter.olderCopiesNote) This cannot be undone."
        alert.addButton(withTitle: "Cancel")
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        return alert
    }

    static func showUnreadableNotes() {
        let alert = NSAlert()
        alert.messageText = "Recall couldn’t open your meeting notes"
        alert.informativeText = "Nothing was deleted. Try again in a moment."
        alert.addButton(withTitle: "OK")
        show(alert)
    }

    static func showResult(_ report: DeletionReport) {
        guard !report.hasFailures else { return showProblem(report) }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Deletion result"
        alert.informativeText = report.summary
        alert.addButton(withTitle: "OK")
        show(alert)
    }

    static func showControlProblem(_ error: any Error) {
        ProblemAlert.show(
            controlProblemTitle,
            message: controlProblemMessage(error),
            details: "\(error)"
        )
    }

    static let controlProblemTitle = "Recall could not save that change"

    static func controlProblemMessage(_ error: any Error) -> String {
        ProblemAlert.advice(for: error)
            + " The Recall menu shows whether Recall is recording."
    }

    static func showProblem(_ report: DeletionReport) {
        ProblemAlert.show(
            problemTitle,
            message: problemMessage(report),
            details: report.errorDetails.joined(separator: "\n")
        )
    }

    static func showProblem(_ error: any Error) {
        ProblemAlert.show(
            problemTitle,
            message: "Some recordings may remain. " + ProblemAlert.advice(for: error),
            details: "\(error)"
        )
    }

    static let problemTitle = "Recall could not delete everything"

    static func problemMessage(_ report: DeletionReport) -> String {
        var message = report.plainSummary
        if report.fileErrors.count > (report.driveCopiesMayRemain ? 1 : 0) {
            message += " Some files could not be removed. Copy Details lists them."
        }
        if report.driveCopiesMayRemain {
            message +=
                " Recall could not ask Google Drive to remove its copies, so they may still be there."
        }
        return message
    }

    @discardableResult
    private static func show(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }
}
