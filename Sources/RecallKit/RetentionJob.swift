import Foundation
import RecallCore
import RecallStorage

public struct RetentionJob: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder
    private let policy: RetentionPolicy
    private let mediaFiles: LazyMediaFiles?
    private let freeSpace: @Sendable (URL) -> Int64?
    private let lastCleanup: CleanupMark?
    private let onRemoval: @Sendable () -> Void

    public init(
        database: RecallDatabase,
        mediaFolder: MediaFolder,
        policy: RetentionPolicy,
        mediaFiles: LazyMediaFiles? = nil,
        lastCleanup: CleanupMark? = nil,
        freeSpace: @escaping @Sendable (URL) -> Int64? = {
            DatabaseUpgrade.availableBytes(in: $0)
        },
        onRemoval: @escaping @Sendable () -> Void = {}
    ) {
        self.database = database
        self.mediaFolder = mediaFolder
        self.policy = policy
        self.mediaFiles = mediaFiles
        self.lastCleanup = lastCleanup
        self.freeSpace = freeSpace
        self.onRemoval = onRemoval
    }

    public func run(
        now: Date = Date(),
        dryRun: Bool = false,
        keepsMedia: Bool = false
    ) throws -> RetentionReport {
        let removal = dryRun ? nil : MediaRemoval(in: mediaFolder.dataDirectory)
        defer { removal?.end() }
        let audioCutoff = now.addingTimeInterval(-Double(policy.audioDays) * Self.day)
        let videoCutoff = now.addingTimeInterval(-Double(policy.videoDays) * Self.day)
        let copyVideoCutoff = OwnWindowReview.oldestVideo(videoDays: policy.videoDays, now: now)
        let textCutoff = policy.textDays.map { now.addingTimeInterval(-Double($0) * Self.day) }
        let local = localOnly(endedBefore: videoCutoff, dryRun: dryRun)
        if (local.expired?.removed ?? 0) > 0 { onRemoval() }
        let expiring = local.expiring
        let witnesses = Set(expiring.flatMap(\.files))
        var copyFiles: [String] = []
        let copyTextCutoff = now.addingTimeInterval(
            -OwnWindowReview.copyLife(textDays: policy.textDays)
        )
        var oldText = RetentionReport(policy: policy, dryRun: false)
        if !dryRun, let textCutoff {
            try deleteOldText(before: textCutoff, copiesBefore: copyTextCutoff, into: &oldText)
        }
        var report = try database.inTransaction {
            let audio = try database.audioSegments.segments(from: .distantPast, to: audioCutoff)
            let audioEnd = Self.deletionEnd(cutoff: audioCutoff, spans: audio.map(Self.span))
            let video = try database.video.segments(from: .distantPast, to: videoCutoff)
                .filter { $0.endedAt < videoCutoff }
            if dryRun {
                let copies = try database.copyVideo(endedBefore: copyVideoCutoff)
                    .filter { $0.endedAt >= videoCutoff }
                var report = RetentionReport(
                    policy: policy,
                    dryRun: true,
                    audioSegments: audio.filter { $0.startedAt < audioEnd },
                    videoSegments: video.filter { !witnesses.holdsWitness(of: $0) } + copies
                )
                report.localOnly = expiring.count
                if let textCutoff {
                    let rows = try database.recentRows(since: textCutoff)
                    report.textRecords = rows.allTextRows - rows.textRows
                }
                return report
            }
            var report = RetentionReport(policy: policy, dryRun: false)
            if !keepsMedia {
                let framesBefore = try database.video.frameCount()
                report.videoSegments = try database.video.deleteSegments(endedBefore: videoCutoff)
                let copies = try database.deleteCopyVideo(endedBefore: copyVideoCutoff)
                report.videoSegments += copies
                copyFiles = copies.map(\.file)
                report.audioSegments = try database.audioSegments.delete(
                    from: .distantPast,
                    to: audioEnd
                )
                report.frames = framesBefore - (try database.video.frameCount())
            }
            if let textCutoff {
                let expired = try database.deleteTextWithCopies(
                    before: textCutoff,
                    copiesBefore: copyTextCutoff
                )
                report.textRecords = oldText.textRecords + expired.records
                report.videoSegments += expired.videoSegments
                copyFiles += expired.videoSegments.map(\.file)
                if report.textRecords > 0 { try database.markPurgePending() }
            }
            return report
        }
        if !dryRun,
            !report.audioSegments.isEmpty || !report.videoSegments.isEmpty
                || report.textRecords > oldText.textRecords
        {
            onRemoval()
        }
        let directory = mediaFolder.dataDirectory
        let earlier = EarlierHistory(database: database, folder: mediaFolder)
        func isPastItsAge(_ recording: EarlierRecording) -> Bool {
            !keepsMedia
                && recording.ended < (recording.kind == .audio ? audioCutoff : videoCutoff)
        }
        func readEarlier() -> [EarlierRecording]? {
            do {
                return try earlier.recordings()
            } catch {
                report.fileErrors.append("recordings from an earlier history: \(error)")
                return nil
            }
        }
        func noteEarlier(_ recordings: [EarlierRecording]?) {
            let playable = recordings?.filter(\.isPlayable) ?? []
            report.earlierExpired = playable.count(where: isPastItsAge)
            report.earlierRecordings = playable.count - report.earlierExpired
            report.backups = DatabaseUpgrade.expiredBackups(in: directory, now: now) {
                earlier.keepsBackup(from: $0, now: now)
            }
        }
        report.localOnly = local.expired?.removed ?? report.localOnly
        report.fileErrors += local.errors
        if dryRun {
            noteEarlier(readEarlier())
            report.budget = storageBudget()?.dryRun(
                now: now,
                leaving: StorageBudget.Leaving(
                    video: report.videoSegments,
                    audio: report.audioSegments,
                    localOnly: expiring
                )
            )
            return report
        }
        do {
            try DriveForgetList.addIfEnabled(copyFiles, in: directory)
        } catch {
            report.fileErrors.append("copies on Google Drive: \(error)")
        }
        deleteFiles(of: &report)
        report.videoSegments += oldText.videoSegments
        report.frames += oldText.frames
        report.filesDeleted += oldText.filesDeleted
        report.fileErrors += oldText.fileErrors
        let found = readEarlier()
        noteEarlier(found)
        for recording in found?.filter(isPastItsAge) ?? [] {
            do {
                if try earlier.remove(recording) { onRemoval() }
            } catch {
                report.fileErrors.append("\(recording.url.lastPathComponent): \(error)")
            }
        }
        removal?.end()
        _ = try? database.purgeDeletedContent(textDeleted: report.textRecords > 0)
        sweepLeftovers(into: &report)
        for name in report.backups {
            do {
                try DatabaseUpgrade.removeBackup(named: name, in: directory)
            } catch {
                report.fileErrors.append("\(name): \(error)")
            }
        }
        report.budget = storageBudget()?.enforce(now: now, keepsMedia: keepsMedia)
        if report.budget?.removedRecordings == true { onRemoval() }
        return report
    }

    private func deleteOldText(
        before cutoff: Date,
        copiesBefore copyCutoff: Date,
        into report: inout RetentionReport
    ) throws {
        let copies = try database.deleteCopiesOfOldText(before: cutoff, copiesBefore: copyCutoff)
        if copies.records > 0 || !copies.videoSegments.isEmpty { onRemoval() }
        report.videoSegments = copies.videoSegments
        report.frames = copies.frames
        do {
            try DriveForgetList.addIfEnabled(
                copies.videoSegments.map(\.file),
                in: mediaFolder.dataDirectory
            )
        } catch {
            report.fileErrors.append("copies on Google Drive: \(error)")
        }
        deleteFiles(of: &report)
        report.textRecords =
            try copies.records
            + database.deleteText(startedBefore: cutoff, onRemoval: onRemoval)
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
            let expired = try coverage.expire(endedBefore: cutoff)
            return ([], expired, expired.errors)
        } catch {
            return ([], nil, ["local-only video: \(error)"])
        }
    }

    private func storageBudget() -> StorageBudget? {
        guard let budgetBytes = policy.budgetBytes else { return nil }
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

    private static let day: TimeInterval = 24 * 60 * 60
    private static let longestRecording: TimeInterval = 10 * 60

    private static func span(_ segment: AudioSegment) -> (start: Date, end: Date) {
        (segment.startedAt, segment.endedAt)
    }

    private func deleteFiles(of report: inout RetentionReport) {
        let files = report.audioSegments.map(\.file) + report.videoSegments.map(\.file)
        for file in files {
            do {
                let present = try FileManager.default.fileExists(
                    atPath: mediaFolder.url(for: file).path
                )
                try mediaFolder.delete(file)
                if present { report.filesDeleted += 1 }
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
            report.unreadRecordings = sweep.unread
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
