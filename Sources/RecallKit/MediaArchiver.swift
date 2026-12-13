import Foundation
import RecallDrive
import RecallStorage

public struct ArchiveReport: Equatable, Sendable {
    public var uploaded: [String] = []
    public var alreadyThere: [String] = []
    public var errors: [String] = []

    public var summary: String {
        var line =
            "Archived \(uploaded.count) files to Google Drive; "
            + "\(alreadyThere.count) were there already."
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

    public func runRetention(_ job: RetentionJob, now: Date = Date()) async throws
        -> (archive: ArchiveReport, retention: RetentionReport?)
    {
        let files = Self.files(goingIn: try job.run(now: now, dryRun: true))
        let archived = await files.isEmpty ? ArchiveReport() : self.archive(files)
        guard archived.errors.isEmpty else { return (archived, nil) }
        return (archived, try job.run(now: now, onlyMedia: Set(files)))
    }

    public func archive(_ files: [String]) async -> ArchiveReport {
        var report = ArchiveReport()
        let stored: Set<String>
        do {
            stored = Set(try await drive.list().map(\.name))
        } catch {
            report.errors.append("\(error)")
            return report
        }
        for file in files {
            if stored.contains(file) {
                report.alreadyThere.append(file)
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
