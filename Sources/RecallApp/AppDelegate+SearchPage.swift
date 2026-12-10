import AppKit
import RecallServer

extension AppDelegate {
    func openSearchPage() {
        let server = sources?.sources.lazy.compactMap { $0 as? LocalServer }.first
        Task {
            do {
                guard let server, let url = try await server.searchPageURL() else {
                    Self.showServerOff(enabled: server?.isEnabled == true)
                    return
                }
                NSWorkspace.shared.open(url)
            } catch {
                logger.error("search page: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private static func showServerOff(enabled: Bool) {
        let alert = NSAlert()
        alert.messageText = "The search page needs the local server"
        if enabled {
            alert.informativeText =
                "The server is turned on but is not running, and the Recall menu says why. "
                + "If its port is in use, set \"server\": {\"port\": ...} in config.json, "
                + "then quit and reopen Recall."
        } else {
            alert.informativeText =
                "Add \"server\": {\"enabled\": true} to config.json in the data folder, "
                + "then quit and reopen Recall."
        }
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}
