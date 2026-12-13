import Foundation
import RecallDrive
import RecallStorage

public struct ArchiveReport: Equatable, Sendable {
    public var uploaded: [String] = []
    public var alreadyThere: [String] = []
    public var errors: [String] = []
    public var offloaded: [String] = []

    public var summary: String {
        var line =
            "Archived \(uploaded.count) files to Google Drive; "
            + "\(alreadyThere.count) were there already; "
            + "\(offloaded.count) removed from this Mac."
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

    public func backUp(_ database: RecallDatabase, finishedBefore cutoff: Date) async throws
        -> ArchiveReport
    {
        let video = try database.video.segments(from: .distantPast, to: cutoff)
            .filter { $0.endedAt < cutoff }
            .map(\.file)
        let audio = try database.audioSegments.segments(from: .distantPast, to: cutoff)
            .filter { $0.endedAt < cutoff }
            .map(\.file)
        let files = (video + audio).filter(isOnThisMac)
        return await files.isEmpty ? ArchiveReport() : archive(files, checksCopies: false)
    }

    func isOnThisMac(_ file: String) -> Bool {
        guard let url = try? mediaFolder.url(for: file) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func matches(_ copy: DriveFile, _ file: String, checksContent: Bool) throws -> Bool {
        let url = try mediaFolder.url(for: file)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map { Int64($0) }
        guard checksContent else { return copy.size == size }
        let md5 = try DriveClient.md5(of: url)
        return copy.size == size && copy.md5Checksum == md5
    }

    public func archive(_ files: [String], checksCopies: Bool = true) async -> ArchiveReport {
        var report = ArchiveReport()
        let stored: [String: DriveFile]
        do {
            let copies = try await drive.list().map { ($0.name, $0) }
            stored = Dictionary(copies) { first, _ in first }
        } catch {
            report.errors.append("\(error)")
            return report
        }
        for file in files {
            if let copy = stored[file] {
                if (try? matches(copy, file, checksContent: checksCopies)) == true {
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
                _ = try await drive.upload(try mediaFolder.url(for: file), name: file)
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
