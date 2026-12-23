import AppKit

struct OtherCopy: Equatable {
    var mine: RecallCopy
    var other: RecallCopy
    var isMineInstalled = true

    static func find(running: URL, folders: [URL]) -> Self? {
        let running = DownloadAdvice.plain(running)
        guard let mine = RecallCopy(at: running) else { return nil }
        let isInstalled = folders.contains {
            DownloadAdvice.plain($0) == DownloadAdvice.plain(running.deletingLastPathComponent())
        }
        let other =
            folders
            .map { DownloadAdvice.plain($0.appending(path: "Recall.app")) }
            .filter { $0 != running }
            .compactMap { RecallCopy(at: $0) }
            .first
        return other.map {
            OtherCopy(mine: mine, other: $0, isMineInstalled: isInstalled)
        }
    }

    var otherAge: RecallCopy.Age {
        guard let mySchema = mine.schema, let otherSchema = other.schema else { return .unknown }
        let age = other.age(against: mine)
        return age == .newer && otherSchema < mySchema ? .unknown : age
    }

    func text(home: String = NSHomeDirectory()) -> String {
        let places =
            "The one open now is in \(DownloadAdvice.folder(of: mine.bundle, home: home)). The "
            + "other one is in \(DownloadAdvice.folder(of: other.bundle, home: home)). With two, "
            + "the wrong one can open when you log in, and an update reaches only the open one."
        let advice =
            switch otherAge {
            case .newer where !isMineInstalled:
                "The other one is newer. Quit Recall and open that one. macOS may ask for "
                    + "permissions again."
            case .older where !isMineInstalled:
                "This one is newer, but it isn’t in an Applications folder. To keep it, quit "
                    + "Recall, drag it into the other one’s folder and choose Replace."
            case .unknown where !isMineInstalled:
                "Recall can’t tell which one is newer. The one open now isn’t in an Applications "
                    + "folder, so quit Recall and open the other one."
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
        var opensFinder = false
        AskedWindow.asking(isActive: { NSApp.isActive && !opensFinder }) {
            opensFinder = alert.runModal() == .alertSecondButtonReturn
        }
        guard opensFinder else { return }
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
