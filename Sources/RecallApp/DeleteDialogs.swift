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
        AskedWindow.asking { show(confirmationAlert(minutes: minutes)) }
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
            + "that time is deleted whole. \(RecentDeleter.olderCopiesNote) This cannot be undone."
        alert.addButton(withTitle: "Cancel")
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        return alert
    }

    static func showResult(
        _ report: DeletionReport,
        askedFrom place: AskedWindow.Place,
        answering: @MainActor (AskedWindow.Place, Bool, () -> Void) -> Void = {
            AskedWindow.answering(askedFrom: $0, takesKeyboard: $1, $2)
        }
    ) {
        let isClean = !report.hasFailures && report.records.purged
        answering(place, isClean) { showResult(report) }
    }

    static func showProblem(_ error: any Error, askedFrom place: AskedWindow.Place) {
        AskedWindow.answering(askedFrom: place, takesKeyboard: false) { showProblem(error) }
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
