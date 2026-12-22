import AppKit
import RecallKit

struct RecallCopy: Equatable {
    static let identifier = "io.github.harsha0912.recall"

    var bundle: URL
    var version: String
    var revision: String?
    var isDeveloperID: Bool

    init(bundle: URL, version: String, revision: String?, isDeveloperID: Bool) {
        self.bundle = bundle
        self.version = version
        self.revision = revision
        self.isDeveloperID = isDeveloperID
    }

    init?(
        at bundle: URL,
        isDeveloperID: (URL) -> Bool = SignedUpdateIdentity.satisfiesDeveloperID
    ) {
        let plist = bundle.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
            info["CFBundleIdentifier"] as? String == Self.identifier
        else { return nil }
        self.init(
            bundle: bundle,
            version: info["CFBundleShortVersionString"] as? String ?? "",
            revision: info["RecallRevision"] as? String,
            isDeveloperID: isDeveloperID(bundle)
        )
    }

    func isNewer(than other: RecallCopy) -> Bool {
        let (mine, theirs) = (Self.parts(version), Self.parts(other.version))
        switch mine.number.compare(theirs.number, options: .numeric) {
        case .orderedDescending: return true
        case .orderedAscending: return false
        case .orderedSame: break
        }
        guard let preview = mine.preview else { return theirs.preview != nil }
        guard let otherPreview = theirs.preview else { return false }
        return preview.compare(otherPreview, options: .numeric) == .orderedDescending
    }

    private static func parts(_ version: String) -> (number: String, preview: String?) {
        let halves = version.split(separator: "-", maxSplits: 1).map(String.init)
        return (halves.first ?? "", halves.count > 1 ? halves[1] : nil)
    }
}

enum DownloadAdvice: Equatable {
    case install
    case replace(URL)
    case chooseCopy
    case keep(URL)
    case keepNewer(URL)

    static func choose(
        download: RecallCopy,
        installed: [RecallCopy],
        running: URL?
    ) -> Self {
        let used = installed.first { $0.bundle.path == running?.path }
        guard let copy = used ?? (installed.count == 1 ? installed.first : nil) else {
            return installed.isEmpty ? .install : .chooseCopy
        }
        if copy.isNewer(than: download) { return .keepNewer(copy.bundle) }
        if !download.isDeveloperID { return .keep(copy.bundle) }
        let isSame =
            copy.isDeveloperID && copy.version == download.version
            && copy.revision != nil && copy.revision == download.revision
        return isSame ? .keep(copy.bundle) : .replace(copy.bundle)
    }

    var existing: URL? {
        switch self {
        case .install, .chooseCopy: nil
        case .replace(let bundle), .keep(let bundle), .keepNewer(let bundle): bundle
        }
    }

    func text(home: String = NSHomeDirectory()) -> String {
        switch self {
        case .install:
            "This is the downloaded copy. Close it and drag Recall into Applications. "
                + "When it has finished copying, open Recall from there."
        case .replace(let bundle):
            "This is the downloaded copy. Your own Recall is in "
                + "\(Self.folder(of: bundle, home: home)).\n\n"
                + "1. Close this copy, and quit Recall if it’s open.\n"
                + "2. Drag the downloaded Recall into that folder and choose Replace.\n"
                + "3. Open Recall from that folder.\n\n"
                + "Your history stays on this Mac."
        case .chooseCopy:
            "This is the downloaded copy. You already have more than one Recall: look in "
                + "Applications and in the Applications folder in your home folder.\n\n"
                + "Close this copy and quit Recall if it’s open. Then drag the downloaded "
                + "Recall into the folder of the one you use, and choose Replace."
        case .keep(let bundle):
            "This is the downloaded copy. Close it and open the Recall you already have in "
                + "\(Self.folder(of: bundle, home: home)). You don’t need to replace it."
        case .keepNewer(let bundle):
            "This is the downloaded copy, and it’s older than the Recall you already have in "
                + "\(Self.folder(of: bundle, home: home)). Close it and keep using that one."
        }
    }

    static func folder(of bundle: URL, home: String) -> String {
        let folder = bundle.deletingLastPathComponent().path
        return switch folder {
        case "/Applications": "Applications"
        case home + "/Applications": "the Applications folder in your home folder"
        default: folder
        }
    }

    @MainActor
    static func current() -> Self {
        let folders = ["/Applications", NSHomeDirectory() + "/Applications"]
        let main = Bundle.main.bundleURL
        let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: RecallCopy.identifier
        )
        .filter { $0.processIdentifier != getpid() }
        .compactMap(\.bundleURL)
        .first { DownloadLaunch.isInstalled($0) }
        var places = folders.map { URL(filePath: "\($0)/Recall.app", directoryHint: .isDirectory) }
        if let running, !places.contains(where: { $0.path == running.path }) {
            places.append(running)
        }
        guard let download = RecallCopy(at: main) else { return .install }
        return choose(
            download: download,
            installed: places.compactMap { RecallCopy(at: $0) },
            running: running
        )
    }

    @MainActor
    func show() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Open Recall from Applications"
        alert.informativeText = text()
        alert.addButton(withTitle: "Close This Copy")
        if existing != nil { alert.addButton(withTitle: "Close and Show My Recall") }
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn, let existing else { return }
        let finder = Process()
        finder.executableURL = URL(filePath: "/usr/bin/open")
        finder.arguments = ["-R", existing.path]
        guard (try? finder.run()) != nil else { return }
        finder.waitUntilExit()
    }
}
