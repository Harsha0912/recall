import AppKit

struct OtherCopy: Equatable, Sendable {
    var mine: URL
    var other: URL

    private static let queue = DispatchQueue(label: "recall.other-copy", qos: .utility)

    static func find(running: URL, folders: [URL]) -> Self? {
        let running = DownloadAdvice.plain(running)
        guard RecallCopy(at: running) != nil else { return nil }
        return
            folders
            .map { DownloadAdvice.plain($0.appending(path: "Recall.app")) }
            .first { $0 != running && RecallCopy(at: $0) != nil }
            .map { OtherCopy(mine: running, other: $0) }
    }

    static func look(_ find: @escaping @Sendable () -> Self?) async -> Self? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: find()) }
        }
    }

    func text(home: String = NSHomeDirectory()) -> String {
        "The one open now is in \(DownloadAdvice.folder(of: mine, home: home)). The other one is in "
            + "\(DownloadAdvice.folder(of: other, home: home)).\n\n"
            + "With two, the wrong one can open when you log in, and Recall’s own updates reach only "
            + "the open one."
    }

    @MainActor
    func show() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "You have two copies of Recall"
        alert.informativeText = text()
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Show Both in Finder")
        var opensFinder = false
        AskedWindow.asking(isActive: { NSApp.isActive && !opensFinder }) {
            opensFinder = alert.runModal() == .alertSecondButtonReturn
        }
        guard opensFinder else { return }
        NSWorkspace.shared.activateFileViewerSelecting([mine, other])
    }
}

extension AppDelegate {
    func watchForOtherCopy() {
        guard !NewInstall.isTest() else { return }
        Task { [weak self] in
            while !Task.isCancelled {
                guard await self?.lookForOtherCopy() != nil else { return }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func explainOtherCopy() {
        guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else { return }
        controller.state.otherCopy?.show()
        Task { await lookForOtherCopy() }
    }

    private func lookForOtherCopy() async {
        let running = Bundle.main.bundleURL
        let folders = DownloadAdvice.applicationsFolders
        let found = await OtherCopy.look { OtherCopy.find(running: running, folders: folders) }
        if controller.state.otherCopy != found { controller.update { $0.otherCopy = found } }
    }
}
