import AppKit
import RecallKit
import RecallServer

extension AppDelegate {
    var localServer: LocalServer? {
        sources?.sources.lazy.compactMap { $0 as? LocalServer }.first
    }

    func openSearchPage() {
        guard controller.state.isDatabaseOpen else { return }
        if !controller.state.isServerEnabled {
            toggleLocalServer()
        }
        queueLifecycle { [weak self] _ in
            await self?.openSearchPageInBrowser()
        }
    }

    private func openSearchPageInBrowser() async {
        guard let server = localServer else { return }
        do {
            guard let url = try await server.searchPageURL() else {
                if await server.isEnabled {
                    Task { Self.showServerNotRunning() }
                }
                return
            }
            NSWorkspace.shared.open(url)
        } catch {
            logger.error("search page: \(String(describing: error), privacy: .public)")
        }
    }

    func toggleLocalServer() {
        setLocalServer(enabled: !controller.state.isServerEnabled)
    }

    func setLocalServer(enabled: Bool) {
        do {
            try ConfigFile.setServerEnabled(enabled, dataDirectory: dataDirectory)
        } catch {
            logger.error("server switch: \(String(describing: error), privacy: .public)")
            Self.showServerProblem("Recall could not save config.json: \(error)")
            return
        }
        logger.log("server switch: enabled \(enabled)")
        controller.update { $0.isServerEnabled = enabled }
        guard let server = localServer else { return }
        queueLifecycle { [weak self] _ in
            do {
                try await server.setEnabled(enabled)
                await self?.refreshSourceLines()
            } catch {
                try? await server.setEnabled(false)
                await self?.serverDidNotStart(error)
            }
        }
    }

    private func serverDidNotStart(_ error: any Error) {
        logger.error("server start: \(String(describing: error), privacy: .public)")
        try? ConfigFile.setServerEnabled(false, dataDirectory: dataDirectory)
        controller.update { $0.isServerEnabled = false }
        refreshSourceLines()
        let text = "The local server could not start: \(error)"
        Task { Self.showServerProblem(text) }
    }

    private static func showServerProblem(_ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Recall could not change the local server"
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }

    private static func showServerNotRunning() {
        let alert = NSAlert()
        alert.messageText = "The search page needs the local server"
        alert.informativeText =
            "The server is turned on but is not running, and the Recall menu says why. "
            + "If its port is in use, set \"server\": {\"port\": ...} in config.json, "
            + "then quit and reopen Recall."
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}
