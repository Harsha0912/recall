import AppKit
import RecallKit

struct RecallCopy: Equatable {
    enum Age: Equatable {
        case older, newer, unknown
    }

    static let identifier = "io.github.harsha0912.recall"

    var bundle: URL
    var version: String
    var revision: String?
    var schema: Int?
    var commitDate: Date?

    init(
        bundle: URL,
        version: String,
        revision: String? = nil,
        schema: Int? = nil,
        commitDate: Date? = nil
    ) {
        self.bundle = bundle
        self.version = version
        self.revision = revision
        self.schema = schema
        self.commitDate = commitDate
    }

    init?(at bundle: URL, now: Date = Date()) {
        let plist = bundle.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
            info["CFBundleIdentifier"] as? String == Self.identifier,
            let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty
        else { return nil }
        self.init(
            bundle: bundle,
            version: version,
            revision: info["RecallRevision"] as? String,
            schema: Self.wholeNumber(info["RecallSchemaVersion"]),
            commitDate: Self.wholeNumber(info["RecallCommitDate"])
                .map { Date(timeIntervalSince1970: TimeInterval($0)) }
                .flatMap { $0 > now ? nil : $0 }
        )
    }

    private static func wholeNumber(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
            !CFNumberIsFloatType(number), number.intValue > 0
        else { return nil }
        return number.intValue
    }

    func age(against other: RecallCopy) -> Age {
        if let schema, let theirs = other.schema, schema > theirs { return .newer }
        let canCompare = schema != nil && other.schema != nil
        switch versionOrder(against: other) {
        case .orderedDescending: return .newer
        case .orderedAscending: return canCompare ? .older : .unknown
        case .orderedSame: break
        }
        guard let commitDate, let theirs = other.commitDate, commitDate != theirs else {
            return .unknown
        }
        if commitDate > theirs { return .newer }
        return canCompare ? .older : .unknown
    }

    func versionOrder(against other: RecallCopy) -> ComparisonResult {
        let (mine, theirs) = (Self.parts(version), Self.parts(other.version))
        let numbers = mine.number.compare(theirs.number, options: .numeric)
        guard numbers == .orderedSame else { return numbers }
        return switch (mine.preview, theirs.preview) {
        case (nil, nil): .orderedSame
        case (nil, _?): .orderedDescending
        case (_?, nil): .orderedAscending
        case (let mine?, let theirs?): mine.compare(theirs, options: .numeric)
        }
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
    case keep(URL?)
    case keepNewer(URL)
    case unsure(URL)

    struct Found: Equatable {
        var bundle: URL
        var copy: RecallCopy?
    }

    static func choose(
        download: RecallCopy?,
        isRelease: Bool,
        found: [Found],
        running: URL?,
        isSameRelease: (URL) -> Bool
    ) -> Self {
        guard isRelease, let download else {
            return .keep(found.count == 1 ? found.first?.bundle : nil)
        }
        if let newer = found.first(where: { $0.copy?.age(against: download) == .newer }) {
            return .keepNewer(newer.bundle)
        }
        guard let used = found.first(where: { $0.bundle == running }) ?? found.first else {
            return .install
        }
        if found.count > 1, used.bundle != running { return .chooseCopy }
        guard let copy = used.copy else { return .unsure(used.bundle) }
        if copy.version == download.version, copy.revision != nil,
            copy.revision == download.revision,
            isSameRelease(copy.bundle)
        {
            return .keep(copy.bundle)
        }
        let canReplace =
            copy.age(against: download) == .older && copy.bundle.lastPathComponent == "Recall.app"
        return canReplace ? .replace(copy.bundle) : .unsure(copy.bundle)
    }

    static func look(
        download: URL,
        isRelease: Bool,
        folders: [URL],
        running: [URL],
        isSameRelease: (URL) -> Bool = SignedUpdateIdentity.satisfiesDeveloperID
    ) -> Self {
        let running = running.map(plain)
        var bundles: [URL] = []
        for folder in folders {
            let bundle = plain(folder.appending(path: "Recall.app"))
            guard FileManager.default.fileExists(atPath: bundle.path), !bundles.contains(bundle)
            else { continue }
            bundles.append(bundle)
        }
        let copy = RecallCopy(at: download)
        if isRelease, let copy,
            let newer = running.first(where: { RecallCopy(at: $0)?.age(against: copy) == .newer })
        {
            return .keepNewer(newer)
        }
        let used = running.first(where: bundles.contains) ?? running.first
        if let used, !bundles.contains(used) { bundles.append(used) }
        return choose(
            download: copy,
            isRelease: isRelease,
            found: bundles.map { Found(bundle: $0, copy: RecallCopy(at: $0)) },
            running: used,
            isSameRelease: isSameRelease
        )
    }

    static func plain(_ bundle: URL) -> URL {
        URL(filePath: bundle.resolvingSymlinksInPath().path, directoryHint: .notDirectory)
    }

    static var applicationsFolders: [URL] {
        let home = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
        return [
            URL(filePath: "/Applications", directoryHint: .isDirectory),
            home.appending(path: "Applications", directoryHint: .isDirectory),
        ]
    }

    @MainActor
    static func current() -> Self {
        look(
            download: Bundle.main.bundleURL,
            isRelease: SignedUpdateIdentity.isRelease,
            folders: applicationsFolders,
            running: NSRunningApplication.runningApplications(
                withBundleIdentifier: RecallCopy.identifier
            )
            .filter { $0.processIdentifier != getpid() }
            .compactMap(\.bundleURL)
            .filter { DownloadLaunch.isInstalled($0) }
        )
    }

    var existing: URL? {
        switch self {
        case .install, .chooseCopy: nil
        case .keep(let bundle): bundle
        case .replace(let bundle), .keepNewer(let bundle), .unsure(let bundle): bundle
        }
    }

    func text(for launch: DownloadLaunch, home: String = NSHomeDirectory()) -> String {
        let place = existing.map { Self.folder(of: $0, home: home) } ?? ""
        let eject = launch == .diskImage ? " Eject the Recall disk," : ""
        let open = launch == .diskImage ? "then open" : "Open"
        switch self {
        case .install:
            return "This is the downloaded copy. Close it and drag Recall into Applications. "
                + "Wait for the copy to finish.\(eject) \(open) Recall from there.\n\n"
                + "Already have Recall in another folder? Don’t copy this one yet. Open yours "
                + "first, then open this download again, and it can say what to do."
        case .replace:
            return "This is the downloaded copy. Your own Recall is in \(place).\n\n"
                + "1. Close this copy. Quit Recall if it’s open, with Quit & Close AI "
                + "Connections if you use it with AI apps. If its menu says “Pause Not Saved”, "
                + "wait until that’s gone.\n"
                + "2. Drag the downloaded Recall into that folder and choose Replace.\n"
                + "3. Wait for the copy to finish.\(eject) \(open) Recall from that folder.\n\n"
                + "Your history stays on this Mac."
        case .chooseCopy:
            return "This is the downloaded copy. You already have more than one Recall: look in "
                + "Applications and in the Applications folder in your home folder.\n\n"
                + "Close this copy and open the Recall you normally use. Then open this download "
                + "again, and it can say what to do with that one."
        case .keep(let bundle?):
            return "This is the downloaded copy. Close it and open the Recall you already have in "
                + "\(place). Don’t replace it with this one."
                + (launch == .translocated && bundle.lastPathComponent == "Recall.app"
                    ? "\n\nIf you see this message again, drag Recall out of that folder in "
                        + "Finder and back in, then open it."
                    : "")
        case .keep(nil):
            return "This is the downloaded copy. Close it.\n\n"
                + "If you already have Recall, open that one and don’t replace it with this "
                + "download. If you don’t, drag Recall into Applications. Wait for the copy to "
                + "finish.\(eject) \(open) Recall from there."
        case .keepNewer:
            return "This is the downloaded copy. The Recall you already have in \(place) is newer. "
                + "Close this one and keep using yours."
        case .unsure:
            return "You already have Recall in \(place), and Recall can’t tell which copy is "
                + "newer.\n\n"
                + "• Moving to the downloaded version? Replace the one you have.\n"
                + "• Built or updated Recall yourself after this download came out? Keep the one "
                + "you have.\n\n"
                + "Your history stays on this Mac either way."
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
    func show(for launch: DownloadLaunch) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Open Recall from Applications"
        alert.informativeText = text(for: launch)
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
