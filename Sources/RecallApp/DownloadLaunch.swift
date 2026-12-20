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
        guard info["SUFeedURL"] != nil, info["SUPublicEDKey"] != nil,
            info["RecallVerificationOnly"] == nil, info["RecallVerificationRevision"] == nil,
            !UpdateAvailability.attendedKeys.contains(where: { info[$0] != nil }),
            bundle.isFileURL, bundle.pathExtension == "app"
        else { return nil }
        let folder = bundle.deletingLastPathComponent()
        if folder.lastPathComponent == "d",
            folder.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                == "AppTranslocation",
            bundle.path.hasPrefix("/private/var/folders/") || bundle.path.hasPrefix("/var/folders/")
        {
            return .translocated
        }
        guard bundle.lastPathComponent == "Recall.app",
            folder.deletingLastPathComponent().path == "/Volumes",
            folder.lastPathComponent.hasPrefix("Recall "), isReadOnly(bundle),
            linkDestination(folder.appending(path: "Applications", directoryHint: .notDirectory))
                == "/Applications"
        else { return nil }
        return .diskImage
    }

    var directions: String {
        switch self {
        case .diskImage:
            "Close this copy first. If you already installed Recall, open it from Applications.\n\n"
                + "To install it, drag Recall onto Applications in the download window. "
                + "Wait for the copy to finish, eject the Recall disk, then open Recall from Applications."
        case .translocated:
            "macOS opened a temporary copy. Close it, then open Recall from Applications in Finder. "
                + "If it isn’t there yet, drag the downloaded Recall app into Applications first."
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
