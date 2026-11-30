import AppKit
import RecallServer

extension AppDelegate {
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
