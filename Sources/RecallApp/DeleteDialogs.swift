import AppKit
import RecallKit

@MainActor
enum DeleteDialogs {
    static func confirm(
        minutes: Int,
        isCurrent: () -> Bool,
        hasRecallWindows: Bool = false,
        ask: (@MainActor (Int) -> NSApplication.ModalResponse)? = nil
    ) -> Bool {
        guard isCurrent() else { return false }
        let answer =
            ask?(minutes)
            ?? AskedWindow.asking {
                show(confirmationAlert(minutes: minutes, hasRecallWindows: hasRecallWindows))
            }
        return answer == .alertSecondButtonReturn && isCurrent()
    }

    static func confirmationAlert(minutes: Int, hasRecallWindows: Bool = false) -> NSAlert {
        let span =
            switch minutes {
            case 60: "hour"
            case RecentDuration.minutesPerDay: "24 hours"
            default: RecentDuration.phrase(minutes: minutes)
            }
        let recallWindows =
            hasRecallWindows
            ? "\n\nRecordings of Recall’s own windows made since the oldest thing deleted go too, "
                + "with everything else in those videos."
            : ""
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete the last \(span)?"
        alert.informativeText =
            "Recall deletes the screen text, pins, transcripts, audio and video it saved "
            + "in the last \(span). A recording that only partly falls in that time is deleted "
            + "whole.\n\nIf a page was already open when that time began, its saved text, title, "
            + "address and pins go too, with very similar copies from just before. If Recall can’t "
            + "tell whether it was open, it keeps the page and says so. Pictures of it from before "
            + "that time stay in your Timeline and still show the page.\n\nA long chat or Terminal "
            + "window is saved in parts. If one was open then, its last part from before that time "
            + "and the part before it go too, and so do earlier parts that were still mostly in "
            + "the window, even if they were saved long before. Recall knows this only for parts "
            + "saved since it last started."
            + "\(recallWindows)\n\n\(RecentDeleter.olderCopiesNote) This cannot be undone."
        alert.addButton(withTitle: "Cancel")
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        return alert
    }

    static func showResult(
        _ report: DeletionReport,
        askedFrom place: AskedWindow.Place,
        answering: @escaping @MainActor (AskedWindow.Place, Bool, () -> Void) -> Void = {
            AskedWindow.answering(askedFrom: $0, takesKeyboard: $1, $2)
        }
    ) async {
        let records = report.records
        let isClean =
            !report.hasFailures && records.purged && !records.mayHaveKeptOpenPage
            && !report.driveCopiesStay
        await RunLoopCall.answer { answering(place, isClean) { showResult(report) } }
    }

    static func wantsRetry(
        of period: DeletionPeriod,
        after error: any Error,
        askedFrom place: AskedWindow.Place,
        answering: @escaping @MainActor (AskedWindow.Place, Bool, () -> Bool) -> Bool = {
            AskedWindow.answering(askedFrom: $0, takesKeyboard: $1, $2)
        }
    ) async -> Bool {
        await RunLoopCall.answer {
            answering(place, false) { wantsRetry(of: period, after: error) }
        }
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

    static func wantsRetry(
        of period: DeletionPeriod,
        after error: any Error,
        pasteboard: NSPasteboard = .general,
        run: @MainActor (NSAlert) -> NSApplication.ModalResponse = show
    ) -> Bool {
        let message = retryMessage(period, after: error)
        while true {
            switch run(retryAlert(message)) {
            case .alertSecondButtonReturn:
                ProblemAlert.copy(
                    problemTitle,
                    message: message,
                    details: "\(error)",
                    to: pasteboard
                )
            case .alertThirdButtonReturn:
                return true
            default:
                return false
            }
        }
    }

    static func retryAlert(_ message: String) -> NSAlert {
        let alert = ProblemAlert.make(problemTitle, message: message)
        alert.addButton(withTitle: "Try Again").hasDestructiveAction = true
        return alert
    }

    static func retryMessage(_ period: DeletionPeriod, after error: any Error) -> String {
        "Some recordings may remain. \(ProblemAlert.advice(for: error))\n\n\(period.retryNote)"
    }

    static func showClockProblem(
        _ period: DeletionPeriod,
        _ error: ClockSetBack,
        askedFrom place: AskedWindow.Place,
        run: @escaping @MainActor (NSAlert) -> NSApplication.ModalResponse = show
    ) async {
        await RunLoopCall.answer {
            AskedWindow.answering(askedFrom: place, takesKeyboard: false) {
                ProblemAlert.show(
                    problemTitle,
                    message: period.clockNote,
                    details: "\(error)",
                    run: run
                )
            }
        }
    }

    static func showMissedRetry(
        _ period: DeletionPeriod,
        run: @escaping @MainActor (NSAlert) -> NSApplication.ModalResponse = show
    ) async {
        await RunLoopCall.answer {
            ProblemAlert.show(
                problemTitle,
                message: period.missedNote,
                details: "the history was not available",
                run: run
            )
        }
    }

    static func showUnfinishedRetry(
        _ period: DeletionPeriod,
        _ error: any Error,
        run: @escaping @MainActor (NSAlert) -> NSApplication.ModalResponse = show
    ) async {
        await RunLoopCall.answer {
            ProblemAlert.show(
                problemTitle,
                message: period.unfinishedNote,
                details: "\(error)",
                run: run
            )
        }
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
    static func show(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }
}
