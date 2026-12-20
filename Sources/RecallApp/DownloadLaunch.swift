import AppKit

enum DownloadLaunch: Equatable {
    case diskImage
    case translocated

    static func location(
        info: [String: Any],
        bundle: URL,
        isReadOnly: (URL) -> Bool = {
            (try? $0.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
        },
        linkDestination: (URL) -> String? = {
            try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)
        }
    ) -> Self? {
        guard info["CFBundleIdentifier"] as? String == "io.github.harsha0912.recall",
            info["CFBundleExecutable"] as? String == "RecallApp",
            info["RecallVerificationOnly"] == nil, info["RecallVerificationRevision"] == nil,
            !UpdateAvailability.attendedKeys.contains(where: { info[$0] != nil }),
            bundle.isFileURL, bundle.lastPathComponent == "Recall.app"
        else { return nil }
        let folder = bundle.deletingLastPathComponent()
        if folder.lastPathComponent == "d",
            folder.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                == "AppTranslocation",
            bundle.path.hasPrefix("/private/var/folders/") || bundle.path.hasPrefix("/var/folders/")
        {
            return .translocated
        }
        let volume = folder.lastPathComponent
        guard folder.deletingLastPathComponent().path == "/Volumes",
            volume == "Recall" || volume.hasPrefix("Recall "), isReadOnly(bundle),
            linkDestination(folder.appending(path: "Applications", directoryHint: .notDirectory))
                == "/Applications"
        else { return nil }
        return .diskImage
    }

    var directions: String {
        switch self {
        case .diskImage:
            "Close this copy first. If you already have Recall, open your existing copy. "
                + "Don’t replace it with this download.\n\n"
                + "To install it, drag Recall onto Applications in the download window. "
                + "Wait for the copy to finish, eject the Recall disk, then open Recall from Applications."
        case .translocated:
            "macOS opened a temporary copy. Close it, then open your existing copy in Finder. "
                + "If this is your first install, drag Recall into Applications and open it there."
        }
    }

    @MainActor
    func showInstructions() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Open Recall from Applications"
        alert.informativeText = directions
        alert.addButton(withTitle: "Close This Copy")
        NSApp.activate()
        alert.runModal()
    }
}
