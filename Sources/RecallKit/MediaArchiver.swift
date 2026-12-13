import Foundation
import RecallDrive
import RecallStorage

public struct ArchiveReport: Equatable, Sendable {
    public var uploaded: [String] = []
    public var alreadyThere: [String] = []
    public var errors: [String] = []
    public var offloaded: [String] = []
    public var forgotten: [String] = []

    public var summary: String {
        var line =
            "Archived \(uploaded.count) files to Google Drive; "
            + "\(alreadyThere.count) were there already; "
            + "\(offloaded.count) removed from this Mac; "
            + "\(forgotten.count) deleted copies removed from Drive."
        if !errors.isEmpty { line += " Not archived: \(errors.joined(separator: "; "))." }
        return line
    }
}

public struct MediaArchiver: Sendable {
    let drive: DriveClient
    let mediaFolder: MediaFolder

    public init(drive: DriveClient, mediaFolder: MediaFolder) {
        self.drive = drive
        self.mediaFolder = mediaFolder
    }

    public static func files(goingIn report: RetentionReport) -> [String] {
        let budget = report.budget
        let video = report.videoSegments + (budget?.videoSegments ?? [])
        let audio = report.audioSegments + (budget?.audioSegments ?? [])
        return video.map(\.file) + audio.map(\.file)
    }

    public func offload(_ job: RetentionJob, now: Date = Date()) async throws
        -> (archive: ArchiveReport, retention: RetentionReport)
    {
        let planned = Self.files(goingIn: try job.run(now: now, dryRun: true))
        let files = planned.filter(isOnThisMac)
        var report = await files.isEmpty ? ArchiveReport() : self.archive(files)
        for file in report.uploaded + report.alreadyThere {
            do {
                try FileManager.default.removeItem(at: try mediaFolder.url(for: file))
                report.offloaded.append(file)
            } catch {
                report.errors.append("\(file): \(error)")
            }
        }
        return (report, try job.run(now: now, keepsMedia: true))
    }

    public func backUp(
        _ database: RecallDatabase,
        finishedBefore cutoff: Date,
        limit: Int = 100
    ) async throws -> ArchiveReport {
        let video = try database.video.segments(from: .distantPast, to: cutoff)
            .filter { $0.endedAt < cutoff }
            .map(\.file)
        let audio = try database.audioSegments.segments(from: .distantPast, to: cutoff)
            .filter { $0.endedAt < cutoff }
            .map(\.file)
        let forget = DriveForgetList.pending(in: mediaFolder.dataDirectory)
        let finished = (video + audio).filter { !forget.contains($0) && isOnThisMac($0) }
        guard !finished.isEmpty || !forget.isEmpty else { return ArchiveReport() }
        var report = ArchiveReport()
        let stored = try await drive.list()
        var handled = forget.subtracting(stored.map(\.name))
        for copy in stored where forget.contains(copy.name) {
            do {
                try await drive.delete(id: copy.id)
                report.forgotten.append(copy.name)
                handled.insert(copy.name)
            } catch {
                report.errors.append("\(copy.name): \(error)")
            }
        }
        try DriveForgetList.remove(handled, in: mediaFolder.dataDirectory)
        let names = Set(stored.map(\.name))
        report.alreadyThere = finished.filter(names.contains)
        let files = Array(finished.filter { !names.contains($0) }.suffix(limit))
        let uploads = await store(files, against: [:])
        report.uploaded = uploads.uploaded
        report.errors += uploads.errors
        return report
    }

    func isOnThisMac(_ file: String) -> Bool {
        guard let url = try? mediaFolder.url(for: file) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func isTrusted(_ copy: DriveFile, of file: String) throws -> Bool {
        guard !copy.id.isEmpty, copy.name == file, (copy.size ?? 0) > 0 else { return false }
        let url = try mediaFolder.url(for: file)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map { Int64($0) }
        let md5 = try DriveClient.md5(of: url)
        return copy.size == size && copy.md5Checksum == md5
    }

    public func archive(_ files: [String]) async -> ArchiveReport {
        let stored: [String: [DriveFile]]
        do {
            stored = try await Dictionary(grouping: drive.list(), by: \.name)
        } catch {
            return ArchiveReport(errors: ["\(error)"])
        }
        return await store(files, against: stored)
    }

    func store(_ files: [String], against stored: [String: [DriveFile]]) async -> ArchiveReport {
        var report = ArchiveReport()
        for file in files {
            if let copies = stored[file] {
                if copies.count > 1 {
                    report.errors.append("\(file): Google Drive has more than one copy")
                } else if let copy = copies.first, (try? isTrusted(copy, of: file)) == true {
                    report.alreadyThere.append(file)
                } else {
                    report.errors.append("\(file): the copy on Google Drive does not match")
                }
                continue
            }
            guard file.hasSuffix(".enc") else {
                report.errors.append("\(file): not an encrypted media file")
                continue
            }
            do {
                let url = try mediaFolder.url(for: file)
                let uploaded = try await drive.upload(url, name: file)
                guard try isTrusted(uploaded, of: file) else {
                    throw DriveError.uploadMismatch(name: file)
                }
                report.uploaded.append(file)
            } catch let error as DriveError where error == .signedOut || error == .driveFull {
                report.errors.append("\(error)")
                return report
            } catch {
                report.errors.append("\(file): \(error)")
            }
        }
        return report
    }
}
