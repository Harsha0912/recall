import AppKit
import RecallKit

extension AppDelegate {
    func hideFromClaude(_ app: FrontApp) {
        let alert = NSAlert()
        do {
            let added = try ConfigFile.hideAppFromClaude(app.bundleID, dataDirectory: dataDirectory)
            logger.log("hide from Claude: \(app.bundleID, privacy: .public) added \(added)")
            alert.messageText =
                added ? "\(app.name) is now hidden from Claude" : "\(app.name) was already hidden"
            alert.informativeText =
                "\(app.bundleID) is in claudeHiddenBundleIDs in config.json. "
                + "New Claude sessions leave it out. Claude sessions already open, the local "
                + "server and Copy context for Claude still show it until you quit and reopen "
                + "Recall and restart those sessions."
        } catch {
            logger.error("hide from Claude: \(String(describing: error), privacy: .public)")
            alert.alertStyle = .critical
            alert.messageText = "Recall could not save config.json"
            alert.informativeText = "\(error)"
        }
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}
