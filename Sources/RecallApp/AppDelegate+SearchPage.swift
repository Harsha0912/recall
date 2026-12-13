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
        searchPanel.restoreLookup = { [weak self] file, context in
            guard let self, self.canAccess(context),
                self.driveSync.canRestore(file, context: context)
            else { return nil }
            return { [weak self] in
                guard let self, self.canAccess(context) else { throw CancellationError() }
                try await self.driveSync.restore(file, context: context)
                guard self.canAccess(context) else { throw CancellationError() }
            }
        }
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
}
