import Foundation

public struct AudioProcess: Hashable, Sendable {
    public var objectID: UInt32
    public var processID: Int32
    public var parentProcessID: Int32
    public var ancestorProcessIDs: [Int32]
    public var bundleID: String
    public var isRunningOutput: Bool
    public var watched: Bool

    public init(
        objectID: UInt32,
        processID: Int32,
        parentProcessID: Int32 = 0,
        ancestorProcessIDs: [Int32] = [],
        bundleID: String = "",
        isRunningOutput: Bool = false,
        watched: Bool = true
    ) {
        self.objectID = objectID
        self.processID = processID
        self.parentProcessID = parentProcessID
        self.ancestorProcessIDs = ancestorProcessIDs
        self.bundleID = bundleID
        self.isRunningOutput = isRunningOutput
        self.watched = watched
    }

    struct Key: Hashable, Sendable {
        var objectID: UInt32
        var processID: Int32
    }

    var key: Key { Key(objectID: objectID, processID: processID) }

    func descends(from app: Int32) -> Bool {
        app > 1
            && (processID == app || parentProcessID == app || ancestorProcessIDs.contains(app))
    }
}

public enum AudioOutputEvent: Hashable, Sendable {
    case list
    case output(objectID: UInt32)
}

public protocol AudioOutputWatch: AnyObject, Sendable {
    func start(onChange: @escaping @Sendable (AudioOutputEvent) -> Void) -> Bool
    func stop()
    func processes() -> [AudioProcess]?
}

public struct PlaybackSilence: Hashable, Sendable {
    public var processID: Int32
    public var bundleID: String
    public var name: String
    public var situation: String
    public var fallback: String

    public init(
        processID: Int32,
        bundleID: String,
        name: String,
        situation: String,
        fallback: String
    ) {
        self.processID = processID
        self.bundleID = bundleID
        self.name = name
        self.situation = situation
        self.fallback = fallback
    }

    static func excludedWithNoWindow(_ app: ListedApp) -> PlaybackSilence {
        PlaybackSilence(
            processID: app.processID,
            bundleID: app.bundleID,
            name: app.bundleID,
            situation: "is excluded and has no window",
            fallback: "an excluded app plays with no window"
        )
    }

    var waitingLine: String {
        "\(name) \(situation); system audio is silenced while \(name) plays"
    }

    var playingLine: String {
        "\(name) is playing and \(situation)"
    }

    func identifies(_ process: AudioProcess) -> Bool {
        process.descends(from: processID)
    }

    func owns(_ process: AudioProcess) -> Bool {
        if identifies(process) { return true }
        let wanted = bundleID.lowercased()
        let id = process.bundleID.lowercased()
        return !wanted.isEmpty && (id == wanted || id.hasPrefix(wanted + "."))
    }
}

public enum PlaybackMapping {
    static let chromiumBrowsers: Set<String> = [
        "com.google.chrome",
        "com.google.chrome.beta",
        "com.google.chrome.dev",
        "com.google.chrome.canary",
        "org.chromium.chromium",
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.beta",
        "com.microsoft.edgemac.dev",
        "com.microsoft.edgemac.canary",
        "com.brave.browser",
        "com.brave.browser.beta",
        "com.brave.browser.nightly",
        "company.thebrowser.browser",
        "com.vivaldi.vivaldi",
        "com.operasoftware.opera",
    ]

    public static func isMappable(browserBundleID: String) -> Bool {
        chromiumBrowsers.contains(browserBundleID.lowercased())
    }
}
