import Foundation
import RecallCore
import RecallStorage

public struct RetentionJob: Sendable {
    let database: RecallDatabase
    let mediaFolder: MediaFolder
    private let policy: RetentionPolicy
    private let mediaFiles: LazyMediaFiles?
    private let freeSpace: @Sendable (URL) -> Int64?
    private let lastCleanup: CleanupMark?
    public var kind = CleanupKind.regular
    var beforeStep: @Sendable (Step, Int) throws -> Void = { _, _ in }

    public init(
        database: RecallDatabase,
        mediaFolder: MediaFolder,
        policy: RetentionPolicy,
        mediaFiles: LazyMediaFiles? = nil,
        lastCleanup: CleanupMark? = nil,
        freeSpace: @escaping @Sendable (URL) -> Int64? = {
            DatabaseUpgrade.availableBytes(in: $0)
        }
    ) {
        self.database = database
        self.mediaFolder = mediaFolder
        self.policy = policy
        self.mediaFiles = mediaFiles
        self.lastCleanup = lastCleanup
        self.freeSpace = freeSpace
    }

    public func run(
        now: Date = Date(),
        dryRun: Bool = false,
        keepsMedia: Bool = false
    ) throws -> RetentionReport {
        let limits = Limits(policy: policy, now: now)
        guard !dryRun else { return try preview(limits, now: now) }
        let directory = mediaFolder.dataDirectory
        var report = RetentionReport(policy: policy, dryRun: false)
        report.backups = DatabaseUpgrade.expiredBackups(in: directory, now: now)
        for name in report.backups {
            do {
                try DatabaseUpgrade.removeBackup(named: name, in: directory)
            } catch {
                report.fileErrors.append("\(name): \(error)")
            }
        }
        let playback = EncryptedFileStore.playbackFolder(for: directory)
        report.fileErrors += EncryptedFileStore.removeAbandonedPlayback(in: playback).errors
        var local = localOnly(endedBefore: limits.video, dryRun: false)
        report.localOnly = local.expired?.removed ?? 0
        let mediaIsDone = keepsMedia || deleteExpiredMedia(limits, into: &report)
        if !local.errors.isEmpty {
            local = localOnly(endedBefore: limits.video, dryRun: false)
            report.localOnly += local.expired?.removed ?? 0
        }
        report.fileErrors += local.errors
        if local.expired?.ranOutOfSpace == true { report.ranOutOfSpace = true }
        guard kind == .regular else { return report }
        let text = deleteExpiredText(limits, into: &report)
        sweepLeftovers(into: &report)
        if mediaIsDone, text.isDone {
            report.budget = storageBudget()?.enforce(now: now, keepsMedia: keepsMedia)
            if report.budget?.ranOutOfSpace == true { report.ranOutOfSpace = true }
        } else if policy.budgetBytes != nil {
            report.problems.append("the storage limit waits until the next regular cleanup")
        }
        if !text.isPurged { finishPurge() }
        return report
    }

    struct Limits {
        let audio: Date
        let video: Date
        let text: Date?
        let copyVideo: Date
        let copyText: Date

        init(policy: RetentionPolicy, now: Date) {
            audio = now.addingTimeInterval(-Double(policy.audioDays) * RetentionJob.day)
            video = now.addingTimeInterval(-Double(policy.videoDays) * RetentionJob.day)
            text = policy.textDays.map { now.addingTimeInterval(-Double($0) * RetentionJob.day) }
            copyVideo = OwnWindowReview.oldestVideo(videoDays: policy.videoDays, now: now)
            copyText = now.addingTimeInterval(-OwnWindowReview.copyLife(textDays: policy.textDays))
        }
    }

    private func preview(_ limits: Limits, now: Date) throws -> RetentionReport {
        let expiring = localOnly(endedBefore: limits.video, dryRun: true)
        let witnesses = Set(expiring.expiring.flatMap(\.files))
        var report = try database.inTransaction {
            let media = try expiredMedia(limits)
            var report = RetentionReport(
                policy: policy,
                dryRun: true,
                audioSegments: media.audio,
                videoSegments: media.video.filter { !witnesses.holdsWitness(of: $0) } + media.copies
            )
            report.localOnly = expiring.expiring.count
            if kind == .regular, let cutoff = limits.text {
                let rows = try database.recentRows(since: cutoff)
                report.textRecords = rows.allTextRows - rows.textRows
            }
            return report
        }
        report.backups = DatabaseUpgrade.expiredBackups(in: mediaFolder.dataDirectory, now: now)
        report.fileErrors += expiring.errors
        report.budget = storageBudget()?.dryRun(
            now: now,
            leaving: StorageBudget.Leaving(
                video: report.videoSegments,
                audio: report.audioSegments,
                localOnly: expiring.expiring
            )
        )
        return report
    }

    func expiredMedia(_ limits: Limits) throws
        -> (audio: [AudioSegment], video: [VideoSegment], copies: [VideoSegment])
    {
        let audio = try database.audioSegments.segments(from: .distantPast, to: limits.audio)
        let audioEnd = Self.deletionEnd(cutoff: limits.audio, spans: audio.map(Self.span))
        let video = try database.video.segments(from: .distantPast, to: limits.video)
        let copies =
            kind == .early
            ? []
            : try database.copyVideo(endedBefore: limits.copyVideo)
                .filter { $0.endedAt >= limits.video }
        return (
            audio.filter { $0.startedAt < audioEnd }, video.filter { $0.endedAt < limits.video },
            copies
        )
    }

    private var coverage: CoverageRetention {
        CoverageRetention(database: database, folder: mediaFolder)
    }

    private func localOnly(endedBefore cutoff: Date, dryRun: Bool)
        -> (expiring: [LocalOnlyMaterial], expired: CoverageExpiry?, errors: [String])
    {
        do {
            if dryRun {
                return (try coverage.localOnly(endedBefore: cutoff), nil, [])
            }
            try beforeStep(.localOnly, 0)
            let expired = try coverage.expire(endedBefore: cutoff)
            return ([], expired, expired.errors)
        } catch {
            var failed = CoverageExpiry()
            failed.ranOutOfSpace = Self.isDiskFull(error)
            return ([], failed, ["local-only video: \(error)"])
        }
    }

    private func storageBudget() -> StorageBudget? {
        guard kind == .regular, let budgetBytes = policy.budgetBytes else { return nil }
        var budget = StorageBudget(
            database: database,
            mediaFolder: mediaFolder,
            budget: budgetBytes,
            deletesOldText: policy.deletesOldTextWhenFull
        )
        if policy.fitsFreeSpace {
            budget.lowSpace = LowSpaceLimit(
                policy: policy,
                free: freeSpace(mediaFolder.dataDirectory),
                lastUsed: lastCleanup.flatMap { $0.used > 0 ? $0.used : nil },
                recorded: recordedSinceLastCleanup()
            )
        }
        return budget
    }

    private func recordedSinceLastCleanup() -> Int64 {
        guard let lastCleanup,
            let recent = try? database.recentRows(
                since: lastCleanup.at.addingTimeInterval(-Self.longestRecording)
            )
        else { return 0 }
        return recent.videoBytes + recent.audioBytes + lastCleanup.leftOver
    }

    static func deletionEnd(cutoff: Date, spans: [(start: Date, end: Date)]) -> Date {
        let stillKept = spans.filter { $0.end > cutoff }.map(\.start)
        return min(cutoff, stillKept.min() ?? cutoff)
    }

    static let day: TimeInterval = 24 * 60 * 60
    private static let longestRecording: TimeInterval = 10 * 60

    private static func span(_ segment: AudioSegment) -> (start: Date, end: Date) {
        (segment.startedAt, segment.endedAt)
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
            if sweep.ranOutOfSpace { report.ranOutOfSpace = true }
        } catch {
            report.fileErrors.append("sweep: \(error)")
            if Self.isDiskFull(error) { report.ranOutOfSpace = true }
        }
    }

    func removeFolderIfEmpty(containing file: String) throws {
        let folder = try mediaFolder.url(for: file).deletingLastPathComponent()
        let contents = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        if contents?.isEmpty == true {
            try FileManager.default.removeItem(at: folder)
        }
    }
}
