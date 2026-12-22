import Foundation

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

    static func isInstalled(
        _ bundle: URL,
        isReadOnly: (URL) -> Bool = {
            (try? $0.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
        }
    ) -> Bool {
        !bundle.path.contains("/AppTranslocation/") && !isReadOnly(bundle)
    }
}
