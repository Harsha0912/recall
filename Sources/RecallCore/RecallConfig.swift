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
        self.hotKeys = hotKeys
    }

    public static var defaultDataDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Recall", isDirectory: true)
    }
}
