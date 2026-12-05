import Foundation

public struct MediaSweepReport: Equatable, Sendable {
    public var removed = 0
    public var errors: [String] = []

    public init(removed: Int = 0, errors: [String] = []) {
        self.removed = removed
        self.errors = errors
    }
}

public struct MediaSweep: Sendable {
    public static let minimumAge: TimeInterval = 15 * 60

    let database: RecallDatabase
    let mediaFolder: MediaFolder
    let playbackFolder: URL

    public init(
        database: RecallDatabase,
        mediaFolder: MediaFolder,
        playbackFolder: URL? = nil
    ) {
        self.database = database
        self.mediaFolder = mediaFolder
        self.playbackFolder =
            playbackFolder ?? EncryptedFileStore.playbackFolder(for: mediaFolder.dataDirectory)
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
