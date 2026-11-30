import Foundation

/// What one `MediaSweep.run` removed.
public struct MediaSweepReport: Equatable, Sendable {
    /// Files deleted.
    public var removed = 0
    /// Files that should have gone but could not be removed.
    public var errors: [String] = []

    public init(removed: Int = 0, errors: [String] = []) {
        self.removed = removed
        self.errors = errors
    }
}

/// Removes files that nothing will ever use again:
/// - media files that no audio or video row points at, for example when
///   deleting the file failed after its row was deleted;
/// - hidden `.partial` files a crash left in the middle of a write;
/// - plain playback copies in the temp folder that a crash left behind.
///
/// It is careful: a file changed in the last `minimumAge` is never touched,
/// because it may be mid-write or its row may not be saved yet. The app runs
/// it at launch and the retention job runs it every few hours.
public struct MediaSweep: Sendable {
    /// Fifteen minutes: longer than any write, playback copy or the gap
    /// between saving a file and saving its row.
    public static let minimumAge: TimeInterval = 15 * 60

    let database: RecallDatabase
    let mediaFolder: MediaFolder
    let playbackFolder: URL

    public init(
        database: RecallDatabase,
        mediaFolder: MediaFolder,
        playbackFolder: URL = EncryptedFileStore.defaultPlaybackFolder
    ) {
        self.database = database
        self.mediaFolder = mediaFolder
        self.playbackFolder = playbackFolder
    }

    public func run(now: Date = Date()) throws -> MediaSweepReport {
        let cutoff = now.addingTimeInterval(-Self.minimumAge)
        let known = try database.mediaFilePaths()
        var report = MediaSweepReport()
        for path in Self.files(under: mediaFolder.root) {
            let relative = "\(MediaFolder.folderName)/\(path)"
            let isPartial = (path as NSString).lastPathComponent.hasPrefix(".")
            guard isPartial || !known.contains(relative) else { continue }
            remove(mediaFolder.root.appendingPathComponent(path), olderThan: cutoff, &report)
        }
        for path in Self.files(under: playbackFolder) {
            remove(playbackFolder.appendingPathComponent(path), olderThan: cutoff, &report)
        }
        return report
    }

    private func remove(_ url: URL, olderThan cutoff: Date, _ report: inout MediaSweepReport) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let changed = attributes?[.modificationDate] as? Date, changed < cutoff else {
            return
        }
        do {
            try FileManager.default.removeItem(at: url)
            report.removed += 1
        } catch {
            report.errors.append("\(url.lastPathComponent): \(error)")
        }
    }

    /// Every regular file under `root`, as paths relative to it.
    static func files(under root: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return [] }
        var paths: [String] = []
        while let path = walker.nextObject() as? String {
            if walker.fileAttributes?[.type] as? FileAttributeType == .typeRegular {
                paths.append(path)
            }
        }
        return paths
    }
}

extension RecallDatabase {
    /// Every media file path an audio or video row points at.
    func mediaFilePaths() throws -> Set<String> {
        try database.locked {
            let statement = try database.prepare(
                "SELECT file FROM audio_segments UNION SELECT file FROM video_segments"
            )
            var paths: Set<String> = []
            while try statement.step() {
                if let path = statement.string(at: 0) {
                    paths.insert(path)
                }
            }
            return paths
        }
    }
}
