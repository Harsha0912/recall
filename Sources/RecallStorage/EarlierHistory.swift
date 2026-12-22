import Darwin
import Foundation

package struct EarlierRecording: Equatable, Sendable {
    package let url: URL
    package let kind: MediaKind
    package let bytes: Int64
    package let started: Date
    package let ended: Date
    package let isPlayable: Bool
    package let mediaFile: String?
    let owner: String?

    package func overlaps(from start: Date, to end: Date) -> Bool {
        started < end && ended >= start
    }
}

struct HistoryStart {
    let date: Date
    private let day: String

    init(date: Date) {
        self.date = date
        day = MediaFolder.day(of: date)
    }

    init?(of file: URL) {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return nil }
        self.init(date: Date(info.st_birthtimespec))
    }

    static func begin(_ file: URL, in directory: URL) throws {
        let now = Date()
        let newest = MediaFolder(dataDirectory: directory).newestFileDate()
        do {
            try mark(file, at: max(now, newest?.addingTimeInterval(2) ?? now))
        } catch {
            guard newest == nil || HistoryStart(of: file).map({ $0.date > now - 60 }) ?? false
            else { throw error }
        }
    }

    static func mark(_ file: URL, at date: Date) throws {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        let seconds = date.timeIntervalSince1970.rounded(.down)
        var created = timespec(
            tv_sec: Int(seconds),
            tv_nsec: Int((date.timeIntervalSince1970 - seconds) * 1e9)
        )
        let size = MemoryLayout<timespec>.size
        guard setattrlist(file.path, &attributes, &created, size, 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func isAfter(created: Date, changed: Date, day fileDay: String?) -> Bool {
        min(created, changed) < date || fileDay.map { $0 < day } ?? false
    }
}

package struct EarlierHistory {
    package static let backupDays = 30
    private static let longestRecording: TimeInterval = 10 * 60
    private static let widestTimeZoneGap: TimeInterval = 26 * 60 * 60

    let database: RecallDatabase
    let folder: MediaFolder
    private let start: HistoryStart?

    package init(database: RecallDatabase, folder: MediaFolder) {
        self.database = database
        self.folder = folder
        start = HistoryStart(of: database.fileURL)
    }

    package var startedAt: Date? { start?.date }

    package func recordings() throws -> [EarlierRecording] {
        let known = try database.mediaFilePaths()
        let paths = MediaSweep.files(under: folder.root)
        let all = Set(paths)
        let sweep = MediaSweep(database: database, mediaFolder: folder)
        let main = paths.compactMap { path -> EarlierRecording? in
            let file = "\(MediaFolder.folderName)/\(path)"
            guard !known.contains(file), !sweep.isPending(path, among: all) else { return nil }
            return recording(
                at: folder.root.appendingPathComponent(path),
                path: path,
                owner: file,
                mediaFile: file
            )
        }
        let coverage = CoverageFiles(dataDirectory: folder.dataDirectory).folder.root
        let local = MediaSweep.files(under: coverage).compactMap { path -> EarlierRecording? in
            let owner = CoverageFiles.witness(forStored: path)
            if let owner, known.contains(owner) { return nil }
            return recording(at: coverage.appendingPathComponent(path), path: path, owner: owner)
        }
        return main + local
    }

    package static func keepsBackup(from date: Date, startedAt: Date, now: Date) -> Bool {
        date < startedAt
            && now < startedAt.addingTimeInterval(Double(backupDays) * 24 * 60 * 60)
    }

    package func keepsBackup(from date: Date, for recordings: [EarlierRecording], now: Date)
        -> Bool
    {
        guard let startedAt, recordings.contains(where: \.isPlayable) else { return false }
        return Self.keepsBackup(from: date, startedAt: startedAt, now: now)
    }

    func hasUnlistedFilesOfItsOwn() -> Bool {
        [folder.root, CoverageFiles(dataDirectory: folder.dataDirectory).folder.root].contains {
            root in
            MediaSweep.files(under: root).contains { path in
                !(path as NSString).lastPathComponent.hasPrefix(".")
                    && !holds(root.appendingPathComponent(path), path: path)
            }
        }
    }

    package func remove(_ recording: EarlierRecording) throws -> Bool {
        try UnsavedMedia.removeIfLoose(recording.url) {
            try recording.owner.map { try !database.isMediaSaved($0) } ?? true
        }
    }

    func holds(_ url: URL, path: String) -> Bool {
        recording(at: url, path: path, owner: nil) != nil
    }

    private func recording(
        at url: URL,
        path: String,
        owner: String?,
        mediaFile: String? = nil
    ) -> EarlierRecording? {
        let name = (path as NSString).lastPathComponent
        guard !name.hasPrefix("."), !PendingMediaRows.isSidecar(path) else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        let created = Date(info.st_birthtimespec)
        let changed = Date(info.st_mtimespec)
        let parts = path.split(separator: "/").map(String.init)
        let day = parts.count == 3 ? parts[1] : nil
        guard start?.isAfter(created: created, changed: changed, day: day) ?? true else {
            return nil
        }
        let time = Self.time(created: created, changed: changed, day: day)
        return EarlierRecording(
            url: url,
            kind: parts.first == MediaKind.audio.rawValue ? .audio : .video,
            bytes: Int64(info.st_size),
            started: time.started,
            ended: time.ended,
            isPlayable: parts.first != CoverageFiles.pageKind,
            mediaFile: mediaFile,
            owner: owner
        )
    }

    private static func time(created: Date, changed: Date, day: String?) -> (
        started: Date, ended: Date
    ) {
        if let end = day.flatMap(MediaFolder.end(ofDay:)),
            min(created, changed) > end.addingTimeInterval(widestTimeZoneGap)
        {
            return (end.addingTimeInterval(-25 * 60 * 60), end)
        }
        return (min(created, changed).addingTimeInterval(-longestRecording), changed)
    }
}

extension Date {
    fileprivate init(_ time: timespec) {
        self.init(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
    }
}
