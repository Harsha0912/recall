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

    public var hotKeys: HotKeySettings
    public var digest: DigestSettings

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
        hotKeys: HotKeySettings = HotKeySettings(),
        digest: DigestSettings = DigestSettings()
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
        self.digest = digest
    }

    public static let legacyDatabaseFileName = "recall.db"

    public static var defaultDataDirectory: URL {
        defaultDataDirectory(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    public static func defaultDataDirectory(home: URL) -> URL {
        let current = home.appendingPathComponent(
            "Library/Application Support/Recall",
            isDirectory: true
        )
        let legacy = home.appendingPathComponent("Recall", isDirectory: true)
        let files = FileManager.default
        let keepsLegacy =
            !files.fileExists(atPath: current.appendingPathComponent(legacyDatabaseFileName).path)
            && files.fileExists(atPath: legacy.appendingPathComponent(legacyDatabaseFileName).path)
            && !files.fileExists(atPath: legacy.appendingPathComponent(".git").path)
        return keepsLegacy ? legacy : current
    }
}
