import AppKit
import RecallKit
import RecallServer
import RecallStorage

extension AppDelegate {
    var localServer: LocalServer? {
        sources?.sources.lazy.compactMap { $0 as? LocalServer }.first
    }

    func openSearchPage() {
        guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else { return }
        searchPanel.show(search: panelSearch, state: controller.state) { [weak self] context in
            self?.canAccess(context) == true
        }
    }

    private func canAccess(_ context: CaptureContext) -> Bool {
        !awayGate.isAway && !controller.state.isAway && !controller.state.isAsleep
            && controller.state.isDatabaseOpen && self.context?.database === context.database
            && self.context?.mediaFiles === context.mediaFiles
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
                var message = "The local server could not start. \(error)"
                do {
                    try await server.setEnabled(false)
                } catch {
                    message += "\n\nRecall could not disable the server. \(error)"
                }
                await self?.serverDidNotStart(message)
            }
        }
    }

    private func serverDidNotStart(_ message: String) {
        let text = Self.rollbackServerSetting(in: dataDirectory, message: message)
        logger.error("server start: \(text, privacy: .private)")
        controller.update { $0.isServerEnabled = false }
        refreshSourceLines()
        Task { Self.showServerProblem(text) }
    }

    static func rollbackServerSetting(in directory: URL, message: String) -> String {
        do {
            try ConfigFile.setServerEnabled(false, dataDirectory: directory)
            return message
        } catch {
            return message + "\n\nRecall could not save the server switch as off. "
                + "It may start on Retry or next launch. Check server.enabled in config.json."
        }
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
}
