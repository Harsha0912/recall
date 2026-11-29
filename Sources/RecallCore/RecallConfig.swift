import Foundation

/// Settings that the app and the CLI both read.
public struct RecallConfig: Equatable, Codable, Sendable {
    /// Where Recall keeps its database and media files.
    public var dataDirectory: URL

    /// Seconds between screen checks. Unchanged screens are skipped, so a short
    /// interval costs little when you are not doing anything.
    public var captureInterval: TimeInterval

    public var exclusions: ExclusionList

    public var transcriptionTier: TranscriptionTier

    public init(
        dataDirectory: URL = RecallConfig.defaultDataDirectory,
        captureInterval: TimeInterval = 2,
        exclusions: ExclusionList = .defaults,
        transcriptionTier: TranscriptionTier = .auto
    ) {
        self.dataDirectory = dataDirectory
        self.captureInterval = captureInterval
        self.exclusions = exclusions
        self.transcriptionTier = transcriptionTier
    }

    /// `~/Recall`. A plain folder in the home directory is easy to find,
    /// back up, or delete.
    public static var defaultDataDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Recall", isDirectory: true)
    }
}
