import AppKit

enum UnsavedPause {
    static let notice = "Pause Not Saved: a Restart May Not Keep It"

    @MainActor
    static func alert(until end: Date?) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Recall is paused, but couldn’t save the pause"
        alert.informativeText = words(until: end)
        alert.addButton(withTitle: "OK")
        return alert
    }

    static func words(until end: Date?) -> String {
        "Recall stays paused until \(end.map { MenuState.time($0) + " or until " } ?? "")you resume, "
            + "and keeps trying to save the pause. Until it’s saved, a restart may not keep it. "
            + "Check that this Mac has free space and that you can change Recall’s data folder."
    }
}
