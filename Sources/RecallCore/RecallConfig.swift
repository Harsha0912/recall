import Foundation

public struct RecallConfig: Equatable, Codable, Sendable {
    public var dataDirectory: URL

    public var captureInterval: TimeInterval

    public var exclusions: ExclusionList

    public var transcriptionTier: TranscriptionTier

    public var visualRecord: VisualRecordSettings

    public var audio: AudioSettings

    public var storage: StorageSettings

    public var server: ServerSettings
    public var alwaysBrowserBundleIDs: [String]
    public var neverBrowserBundleIDs: [String]
    public var claudeHidden = ShareFilter()

    public var hotKeys: HotKeySettings

    public init(
        dataDirectory: URL = RecallConfig.defaultDataDirectory,
        captureInterval: TimeInterval = 2,
        exclusions: ExclusionList = .defaults,
        transcriptionTier: TranscriptionTier = .auto,
        visualRecord: VisualRecordSettings = VisualRecordSettings(),
        audio: AudioSettings = AudioSettings(),
        storage: StorageSettings = StorageSettings(),
        server: ServerSettings = ServerSettings(),
        alwaysBrowserBundleIDs: [String] = [],
        neverBrowserBundleIDs: [String] = [],
        hotKeys: HotKeySettings = HotKeySettings()
    ) {
        self.dataDirectory = dataDirectory
        self.captureInterval = captureInterval
        self.exclusions = exclusions
        self.transcriptionTier = transcriptionTier
        self.visualRecord = visualRecord
        self.audio = audio
        self.storage = storage
        self.server = server
        self.alwaysBrowserBundleIDs = alwaysBrowserBundleIDs
        self.neverBrowserBundleIDs = neverBrowserBundleIDs
        self.hotKeys = hotKeys
    }

    public static let legacyDatabaseFileName = "recall.db"

    package static let restoredFileName = "full-backup-source.json"

    var isRestored: Bool {
        let file = dataDirectory.appendingPathComponent(Self.restoredFileName)
        return FileManager.default.fileExists(atPath: file.path)
    }

    public static var defaultDataDirectory: URL {
        defaultDataDirectory(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    public static func legacyDataDirectory(home: URL) -> URL {
        home.appendingPathComponent("Recall", isDirectory: true)
    }

    private static func currentDataDirectory(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Recall", isDirectory: true)
    }

    package static func otherDefaultDirectory(
        for dataDirectory: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let current = currentDataDirectory(home: home)
        let legacy = legacyDataDirectory(home: home)
        switch dataDirectory.standardizedFileURL.path {
        case legacy.standardizedFileURL.path: return current
        case current.standardizedFileURL.path:
            let files = FileManager.default
            guard (try? files.destinationOfSymbolicLink(atPath: legacy.path)) == nil else {
                return legacy
            }
            let checkout = legacy.appendingPathComponent(".git").path
            return files.fileExists(atPath: checkout) ? nil : legacy
        default: return nil
        }
    }

    public static func defaultDataDirectory(home: URL) -> URL {
        let current = currentDataDirectory(home: home)
        let legacy = legacyDataDirectory(home: home)
        let files = FileManager.default
        let keepsLegacy =
            !files.fileExists(atPath: current.appendingPathComponent(legacyDatabaseFileName).path)
            && files.fileExists(atPath: legacy.appendingPathComponent(legacyDatabaseFileName).path)
            && !files.fileExists(atPath: legacy.appendingPathComponent(".git").path)
        return keepsLegacy ? legacy : current
    }
}
