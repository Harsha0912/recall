import AppKit

struct OtherCopy: Equatable {
    var mine: RecallCopy
    var other: RecallCopy

    static func find(running: URL, folders: [URL]) -> Self? {
        let running = DownloadAdvice.plain(running)
        guard let mine = RecallCopy(at: running) else { return nil }
        let other =
            folders
            .map { DownloadAdvice.plain($0.appending(path: "Recall.app")) }
            .filter { $0 != running }
            .compactMap { RecallCopy(at: $0) }
            .first
        return other.map { OtherCopy(mine: mine, other: $0) }
    }

    func text(home: String = NSHomeDirectory()) -> String {
        let places =
            "The one open now is in \(DownloadAdvice.folder(of: mine.bundle, home: home)). The "
            + "other one is in \(DownloadAdvice.folder(of: other.bundle, home: home)). With two, "
            + "the wrong one can open when you log in, and only one of them gets updates."
        let advice =
            switch other.age(against: mine) {
            case .newer:
                "The other one is newer. To switch, quit Recall, move this older copy to the "
                    + "Trash and open the other one. macOS may ask for permissions again."
            case .older:
                "This one is newer. Move the other one to the Trash."
            case .unknown:
                "Recall can’t tell which one is newer. Keep the one you use and move the other "
                    + "one to the Trash."
            }
        return "\(places)\n\n\(advice)\n\nYour history isn’t inside either copy, so it stays. "
            + "Afterwards, check Open at Login in Settings. If AI apps or the recall command used "
            + "the copy you removed, connect them again."
    }

    @MainActor
    func show() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "You have two copies of Recall"
        alert.informativeText = text()
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Show Both in Finder")
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        NSWorkspace.shared.activateFileViewerSelecting([mine.bundle, other.bundle])
    }
}

extension AppDelegate {
    func watchForOtherCopy() {
        guard !NewInstall.isTest() else { return }
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.lookForOtherCopy()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    func explainOtherCopy() {
        guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else { return }
        lookForOtherCopy()
        controller.state.otherCopy?.show()
        lookForOtherCopy()
    }

    private func lookForOtherCopy() {
        let found = OtherCopy.find(
            running: Bundle.main.bundleURL,
            folders: DownloadAdvice.applicationsFolders
        )
        if controller.state.otherCopy != found { controller.update { $0.otherCopy = found } }
    }
}
