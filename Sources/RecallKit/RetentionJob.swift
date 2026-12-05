import Foundation
import RecallCore
import RecallStorage

public struct RetentionJob: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder
    private let policy: RetentionPolicy
    private let mediaFiles: LazyMediaFiles?

    public init(
        database: RecallDatabase,
        mediaFolder: MediaFolder,
        policy: RetentionPolicy,
        mediaFiles: LazyMediaFiles? = nil
    ) {
        self.database = database
        self.mediaFolder = mediaFolder
        self.policy = policy
        self.mediaFiles = mediaFiles
    }

    public func run(now: Date = Date(), dryRun: Bool = false) throws -> RetentionReport {
        let audioCutoff = now.addingTimeInterval(-Double(policy.audioDays) * Self.day)
        let videoCutoff = now.addingTimeInterval(-Double(policy.videoDays) * Self.day)
        var report = try database.inTransaction {
            let audio = try database.audioSegments.segments(from: .distantPast, to: audioCutoff)
            let audioEnd = Self.deletionEnd(cutoff: audioCutoff, spans: audio.map(Self.span))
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
            _ = try? database.purgeDeletedContent(textDeleted: false)
            deleteFiles(of: &report)
            sweepLeftovers(into: &report)
            report.budget = try enforceBudget(now: now)
        }
        return report
    }

    private func enforceBudget(now: Date) throws -> BudgetReport? {
        guard let budget = policy.budgetBytes else { return nil }
        return try StorageBudget(
            database: database,
            mediaFolder: mediaFolder,
            budget: budget,
            deletesOldText: policy.deletesOldTextWhenFull
        ).enforce(now: now)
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
