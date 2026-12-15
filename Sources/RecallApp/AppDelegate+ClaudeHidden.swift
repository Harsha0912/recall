import AppKit
import RecallKit

extension AppDelegate {
    func hideFromClaude(_ app: FrontApp) {
        let alert = NSAlert()
        do {
            let added = try ConfigFile.hideAppFromClaude(app.bundleID, dataDirectory: dataDirectory)
            logger.log("hide from Claude: \(app.bundleID, privacy: .public) added \(added)")
            alert.messageText = "Claude can no longer read \(app.name)"
            alert.informativeText =
                "Recall added \(app.bundleID) to claudeHiddenBundleIDs in config.json. "
                + "New Claude sessions leave it out. Quit and reopen Recall to apply it "
                + "to the local server too."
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
