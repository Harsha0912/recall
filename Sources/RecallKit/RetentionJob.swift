import Foundation
import RecallCore
import RecallStorage

/// Deletes audio and video older than the retention policy allows. It never
/// deletes text: screen moments and transcripts stay forever.
///
/// The app runs it at launch and every few hours, and `recall retention run`
/// runs it by hand. The rows go first, in one transaction, then the files.
/// A file that cannot be removed is reported, and its row is already gone,
/// the same as `RecentDeleter`.
///
///     let job = RetentionJob(database: db, mediaFolder: folder, policy: policy)
///     let report = try job.run(now: Date())
public struct RetentionJob: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder
    private let policy: RetentionPolicy

    public init(database: RecallDatabase, mediaFolder: MediaFolder, policy: RetentionPolicy) {
        self.database = database
        self.mediaFolder = mediaFolder
        self.policy = policy
    }

    /// Deletes every audio segment that ended more than `policy.audioDays`
    /// before `now`, and every video segment (with its frames) that ended
    /// more than `policy.videoDays` before `now`.
    ///
    /// `now` is a parameter so tests can use a made-up clock. With `dryRun`
    /// nothing is deleted and the report lists what would go.
    public func run(now: Date = Date(), dryRun: Bool = false) throws -> RetentionReport {
        let audioCutoff = now.addingTimeInterval(-Double(policy.audioDays) * Self.day)
        let videoCutoff = now.addingTimeInterval(-Double(policy.videoDays) * Self.day)
        var report = try database.inTransaction {
            let audio = try database.audioSegments.segments(from: .distantPast, to: audioCutoff)
            let audioEnd = Self.deletionEnd(cutoff: audioCutoff, spans: audio.map(Self.span))
            // Video uses the visual record's own rule, the one
            // `VideoRetention.purgeVideo(olderThan:)` runs.
            let video = try database.video.segments(from: .distantPast, to: videoCutoff)
                .filter { $0.endedAt < videoCutoff }
            if dryRun {
                return RetentionReport(
                    policy: policy,
                    dryRun: true,
                    audioSegments: audio.filter { $0.startedAt < audioEnd },
                    videoSegments: video
                )
            }
            let framesBefore = try database.video.frameCount()
            let deletedVideo = try database.video.deleteSegments(endedBefore: videoCutoff)
            return RetentionReport(
                policy: policy,
                dryRun: false,
                audioSegments: try database.audioSegments.delete(from: .distantPast, to: audioEnd),
                videoSegments: deletedVideo,
                frames: framesBefore - (try database.video.frameCount())
            )
        }
        if !dryRun {
            // Retention deletes no text, so only the WAL needs clearing.
            _ = try? database.purgeDeletedContent(textDeleted: false)
            deleteFiles(of: &report)
            sweepLeftovers(into: &report)
        }
        return report
    }

    /// Where the delete must stop so that only segments that ended by
    /// `cutoff` go.
    ///
    /// The stores delete every segment that starts before the end of the
    /// range. A segment that started before the cutoff but ends after it is
    /// still partly inside the retention window and must stay. Stopping at
    /// the earliest start of such a segment keeps it, and every segment that
    /// starts earlier than that ended by the cutoff.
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

    /// Removes old files that no row points at. Its file clock is the real
    /// one, not `now`, because it compares against file change times.
    private func sweepLeftovers(into report: inout RetentionReport) {
        do {
            let sweep = try MediaSweep(database: database, mediaFolder: mediaFolder).run()
            report.sweptFiles = sweep.removed
            report.fileErrors += sweep.errors
        } catch {
            report.fileErrors.append("sweep: \(error)")
        }
    }

    /// Removes the day folder once its last file is gone, so old days do not
    /// leave empty folders behind forever.
    private func removeFolderIfEmpty(containing file: String) throws {
        let folder = try mediaFolder.url(for: file).deletingLastPathComponent()
        let contents = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        if contents?.isEmpty == true {
            try FileManager.default.removeItem(at: folder)
        }
    }
}
