import Foundation
import RecallCore
import RecallStorage

public struct RetentionJob: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder
    private let policy: RetentionPolicy
    private let mediaFiles: LazyMediaFiles?
    private let freeSpace: @Sendable (URL) -> Int64?

    public init(
        database: RecallDatabase,
        mediaFolder: MediaFolder,
        policy: RetentionPolicy,
        mediaFiles: LazyMediaFiles? = nil,
        freeSpace: @escaping @Sendable (URL) -> Int64? = {
            DatabaseUpgrade.availableBytes(in: $0)
        }
    ) {
        self.database = database
        self.mediaFolder = mediaFolder
        self.policy = policy
        self.mediaFiles = mediaFiles
        self.freeSpace = freeSpace
    }

    public func run(now: Date = Date(), dryRun: Bool = false) throws -> RetentionReport {
        let directory = mediaFolder.dataDirectory
        if !dryRun, try DriveSettings.protectsRecordings(in: directory) {
            throw DriveRetentionError.enabled
        }
        let audioCutoff = now.addingTimeInterval(-Double(policy.audioDays) * Self.day)
        let videoCutoff = now.addingTimeInterval(-Double(policy.videoDays) * Self.day)
        let textCutoff = policy.textDays.map { now.addingTimeInterval(-Double($0) * Self.day) }
        var report = try database.inTransaction {
            let audio = try database.audioSegments.segments(from: .distantPast, to: audioCutoff)
            let audioEnd = Self.deletionEnd(cutoff: audioCutoff, spans: audio.map(Self.span))
            let video = try database.video.segments(from: .distantPast, to: videoCutoff)
                .filter { $0.endedAt < videoCutoff }
            if dryRun {
                var report = RetentionReport(
                    policy: policy,
                    dryRun: true,
                    audioSegments: audio.filter { $0.startedAt < audioEnd },
                    videoSegments: video
                )
                if let textCutoff {
                    let rows = try database.recentRows(since: textCutoff)
                    report.textRecords = rows.allTextRows - rows.textRows
                }
                return report
            }
            let framesBefore = try database.video.frameCount()
            let deletedVideo = try database.video.deleteSegments(endedBefore: videoCutoff)
            var report = RetentionReport(
                policy: policy,
                dryRun: false,
                audioSegments: try database.audioSegments.delete(from: .distantPast, to: audioEnd),
                videoSegments: deletedVideo,
                frames: framesBefore - (try database.video.frameCount())
            )
            if let textCutoff {
                report.textRecords =
                    try database.moments.delete(from: .distantPast, to: textCutoff)
                    + database.transcripts.delete(from: .distantPast, to: textCutoff)
            }
            return report
        }
        report.backups = DatabaseUpgrade.expiredBackups(in: directory, now: now)
        if dryRun {
            report.budget = storageBudget(now: now)?.dryRun(
                now: now,
                leaving: (report.videoSegments, report.audioSegments)
            )
            return report
        }
        purgeDeletedContent(report)
        deleteFiles(of: &report)
        sweepLeftovers(into: &report)
        removeBackups(in: &report)
        report.budget = storageBudget(now: now)?.enforce(now: now)
        return report
    }

    public func runNonMediaCleanup(now: Date = Date()) throws -> RetentionReport {
        var report = RetentionReport(policy: policy, dryRun: false)
        if let days = policy.textDays {
            let cutoff = now.addingTimeInterval(-Double(days) * Self.day)
            report.textRecords = try database.inTransaction {
                try database.moments.delete(from: .distantPast, to: cutoff)
                    + database.transcripts.expireKeepingAudioHistory(before: cutoff)
            }
        }
        purgeDeletedContent(report)
        report.backups = DatabaseUpgrade.expiredBackups(in: mediaFolder.dataDirectory, now: now)
        removeBackups(in: &report)
        return report
    }

    private func purgeDeletedContent(_ report: RetentionReport) {
        let purged = (try? database.purgeDeletedContent(textDeleted: report.textRecords > 0))
        if report.textRecords > 0, purged != true {
            database.markPurgePending()
        }
    }

    private func removeBackups(in report: inout RetentionReport) {
        let directory = mediaFolder.dataDirectory
        for name in report.backups {
            do {
                try DatabaseUpgrade.removeBackup(named: name, in: directory)
            } catch {
                report.fileErrors.append("\(name): \(error)")
            }
        }
    }

    private func storageBudget(now: Date) -> StorageBudget? {
        budgetBytes(now: now).map { budget in
            StorageBudget(
                database: database,
                mediaFolder: mediaFolder,
                budget: budget,
                deletesOldText: policy.deletesOldTextWhenFull
            )
        }
    }

    private func budgetBytes(now: Date) -> Int64? {
        guard policy.fitsFreeSpace,
            let used = try? StorageUsage.measure(
                dataDirectory: mediaFolder.dataDirectory,
                database: database,
                now: now,
                growth: false
            ).sizes.total
        else { return policy.budgetBytes }
        return policy.budget(used: used, free: freeSpace(mediaFolder.dataDirectory))
    }

    static func deletionEnd(cutoff: Date, spans: [(start: Date, end: Date)]) -> Date {
        let stillKept = spans.filter { $0.end > cutoff }.map(\.start)
        return min(cutoff, stillKept.min() ?? cutoff)
    }

    private static let day: TimeInterval = 24 * 60 * 60

    private static func span(_ segment: AudioSegment) -> (start: Date, end: Date) {
        (segment.startedAt, segment.endedAt)
    }

    private func deleteFiles(of report: inout RetentionReport) {
        let files = report.audioSegments.map(\.file) + report.videoSegments.map(\.file)
        for file in files {
            do {
                try mediaFolder.delete(file)
                report.filesDeleted += 1
                try removeFolderIfEmpty(containing: file)
            } catch {
                report.fileErrors.append("\(file): \(error)")
            }
        }
    }

    private func sweepLeftovers(into report: inout RetentionReport) {
        do {
            let sweep = try MediaSweep(
                database: database,
                mediaFolder: mediaFolder,
                mediaFiles: mediaFiles
            ).run()
            report.sweptFiles = sweep.removed
            report.fileErrors += sweep.errors
        } catch {
            report.fileErrors.append("sweep: \(error)")
        }
    }

    private func removeFolderIfEmpty(containing file: String) throws {
        let folder = try mediaFolder.url(for: file).deletingLastPathComponent()
        let contents = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        if contents?.isEmpty == true {
            try FileManager.default.removeItem(at: folder)
        }
    }
}
