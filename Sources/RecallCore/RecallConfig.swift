import Foundation

/// Settings that the app and the CLI both read.
public struct RecallConfig: Equatable, Codable, Sendable {
    /// Where Recall keeps its database and media files.
    public var dataDirectory: URL

    /// Seconds between screen checks. Unchanged screens are skipped, so a short
    /// interval costs little when you are not doing anything.
    public var captureInterval: TimeInterval

    public var exclusions: ExclusionList

    /// `auto` follows the Mac's memory. It also picks the visual record and
    /// retention defaults (see `TierDefaults`).
    public var transcriptionTier: TranscriptionTier

    /// What `config.json` set for the visual record. Unset fields fall back
    /// to `TierDefaults`; read the result with `VisualRecordPolicy.resolve`.
    public var visualRecord: VisualRecordSettings

    /// What `config.json` set for audio. Read it with `RetentionPolicy.resolve`.
    public var audio: AudioSettings

    /// What `config.json` set for the local server. Off unless it says so.
    public var server: ServerSettings
    /// Shortcuts that pause recording or flip call mode from any app.
    public var hotKeys: HotKeySettings

    public init(
        dataDirectory: URL = RecallConfig.defaultDataDirectory,
        captureInterval: TimeInterval = 2,
        exclusions: ExclusionList = .defaults,
        transcriptionTier: TranscriptionTier = .auto,
        visualRecord: VisualRecordSettings = VisualRecordSettings(),
        audio: AudioSettings = AudioSettings(),
        server: ServerSettings = ServerSettings(),
        hotKeys: HotKeySettings = HotKeySettings()
    ) {
        self.dataDirectory = dataDirectory
        self.captureInterval = captureInterval
        self.exclusions = exclusions
        self.transcriptionTier = transcriptionTier
        self.visualRecord = visualRecord
        self.audio = audio
        self.server = server
        self.hotKeys = hotKeys
    }

    /// `~/Recall`. A plain folder in the home directory is easy to find,
    /// back up, or delete.
    public static var defaultDataDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Recall", isDirectory: true)
    }
}
