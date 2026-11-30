import AppKit
import RecallServer

/// Opens the search page from the app. Not in the menu yet: the menu work
/// adds an item whose action calls `openSearchPage()`.
extension AppDelegate {
    /// Opens the search page in the default browser with a one-time link.
    /// When the server is off, says how to turn it on instead.
    func openSearchPage() {
        let server = sources?.sources.lazy.compactMap { $0 as? LocalServer }.first
        Task {
            do {
                guard let url = try await server?.searchPageURL() else {
                    Self.showServerOff()
                    return
                }
                NSWorkspace.shared.open(url)
            } catch {
                logger.error("search page: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private static func showServerOff() {
        let alert = NSAlert()
        alert.messageText = "The search page needs the local server"
        alert.informativeText =
            "Add \"server\": {\"enabled\": true} to config.json in the data folder, "
            + "then quit and reopen Recall."
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}
