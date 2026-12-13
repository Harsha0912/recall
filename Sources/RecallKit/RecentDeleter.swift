import Foundation
import RecallStorage

public struct RecentDeleter: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder
    private let calendar: Calendar

    public init(
        database: RecallDatabase,
        mediaFolder: MediaFolder,
        calendar: Calendar = .current
    ) {
        self.database = database
        self.mediaFolder = mediaFolder
        self.calendar = calendar
    }

    @discardableResult
    public func deleteLast(minutes: Int, now: Date = Date()) throws -> DeletionReport {
        try delete(
            from: now.addingTimeInterval(-Double(minutes) * 60),
            to: .distantFuture,
            now: now
        )
    }

    @discardableResult
    public func delete(from start: Date, to end: Date, now: Date = Date()) throws
        -> DeletionReport
    {
        guard start < end else { return DeletionReport(records: DeletedRecords()) }
        let directory = mediaFolder.dataDirectory
        var report = try DigestStateFile.locked(in: directory) {
            let settings = try? ConfigFile.load(dataDirectory: directory).digest
            let digests = DigestFolder(
                dataDirectory: directory,
                calendar: calendar,
                plainFolder: settings?.plainTextFolderURL()
            )
            let plainIdentity = digests.plainIdentity
            let hasFolder = try digests.hasDigestDirectory
            var cleanup = try DigestCleanup.read(in: directory)
            let inactive =
                settings?.isEnabled == false && digests.plainFolder == nil
                && !hasFolder && !cleanup.hasExports
                && !ProcessLock.digestWorker.isHeld(in: directory)
            let request = DateInterval(start: start, end: end)
            let retries = cleanup.pending(for: request)
            var state: DigestState
            var statusProblem: String?
            do {
                state = try DigestStateFile.read(in: directory)
            } catch DigestFailure.stateUnreadable(let reason) {
                if inactive && retries.isEmpty {
                    return DeletionReport(records: try database.deleteRecords(from: start, to: end))
                }
                guard !ProcessLock.digestWorker.isHeld(in: directory) else {
                    throw DigestFailure.stateUnreadable(reason)
                }
                state = DigestState()
                statusProblem = DigestFailure.stateUnreadable(reason).description
            }
            let allowMissingStatus = inactive && state.pending == nil
            var affected = Set<String>()
            var range: DateInterval?
            let records = try database.deleteRecords(from: start, to: end) { sources in
                if sources == nil,
                    retries.contains(where: {
                        $0.requestedStart == start.timeIntervalSinceReferenceDate
                    })
                {
                    return
                }
                let expanded = DateInterval(
                    start: min(start, sources?.start ?? start),
                    end: max(end, sources?.end ?? end)
                )
                range = expanded
                let cutoff = max(min(end, now.addingTimeInterval(1)), sources?.end ?? .distantPast)
                affected = Set(DigestDay.days(from: expanded.start, until: cutoff, in: calendar))
                affected.formUnion(try digests.sealedDays(overlapping: expanded))
                if let pending = state.pending,
                    pending.coverage.start < expanded.end, pending.coverage.end > expanded.start
                {
                    affected.insert(pending.day)
                }
                if !affected.isEmpty {
                    state.deleted(days: Array(affected), overlapping: expanded)
                    if !allowMissingStatus {
                        try DigestStateFile.recordDeletion(
                            days: affected,
                            in: directory,
                            state: &state
                        )
                    }
                    if statusProblem == nil {
                        do {
                            try DigestStateFile.write(state, in: directory)
                        } catch  where allowMissingStatus {
                            return
                        }
                    }
                }
                if !inactive {
                    try cleanup.remember(expanded, for: request, in: directory)
                }
            }
            var report = DeletionReport(records: records)
            if let statusProblem { report.fileErrors.append(statusProblem) }
            if settings == nil {
                report.fileErrors.append(
                    "Recall could not read config.json. Any plain text digest copies may remain. "
                        + "Fix config.json and retry deletion for the same time range."
                )
            }
            let removal = digests.removeFiles(
                overlapping: range,
                retrying: retries,
                plainIdentity: plainIdentity
            )
            report.digestsDeleted = removal.sealed
            report.plainDigestsDeleted = removal.plain
            report.fileErrors += removal.failures
            let additional = Set(removal.sealed + removal.plain).subtracting(affected).filter {
                retries.isEmpty || !digests.exists(day: $0)
            }
            if !additional.isEmpty {
                state.deleted(days: Array(additional), overlapping: range)
                do {
                    try DigestStateFile.recordDeletion(
                        days: additional,
                        in: directory,
                        state: &state
                    )
                    if statusProblem == nil { try DigestStateFile.write(state, in: directory) }
                    affected.formUnion(additional)
                } catch {
                    report.fileErrors.append("\(DigestStateFile.fileName): \(error)")
                }
            }
            let sameFolder = digests.plainIdentity == plainIdentity
            if settings != nil, removal.failures.isEmpty, sameFolder,
                !cleanup.pending(for: request).isEmpty
            {
                do {
                    try cleanup.finish(request, plainIdentity: plainIdentity, in: directory)
                } catch {
                    report.fileErrors.append(
                        "Could not finish digest cleanup. Retry the same deletion."
                    )
                }
            }
            report.fileErrors += cleanup.warnings(
                for: request,
                current: sameFolder ? plainIdentity : nil
            )
            if hasFolder {
                report.daysWithoutDigest = affected.sorted()
            }
            return report
        }
        let records = report.records
        let files = records.audioSegments.map(\.file) + records.videoSegments.map(\.file)
        for file in files {
            do {
                try mediaFolder.delete(file)
                report.filesDeleted += 1
            } catch {
                report.fileErrors.append("\(file): \(error)")
            }
        }
        report.filesDeleted += PendingMediaRows.discard(in: mediaFolder, writtenSince: start)
        if GoogleDriveSwitch.isOn(in: mediaFolder.dataDirectory) {
            do {
                try DriveForgetList.add(files, in: mediaFolder.dataDirectory)
            } catch {
                report.fileErrors.append("copies on Google Drive: \(error)")
            }
        }
        return report
    }
}

public struct DeletionReport: Equatable, Sendable {
    public var records: DeletedRecords
    public var filesDeleted = 0
    public var fileErrors: [String] = []
    public var digestsDeleted: [String] = []
    public var plainDigestsDeleted: [String] = []
    public var daysWithoutDigest: [String] = []

    public init(records: DeletedRecords) {
        self.records = records
    }

    public var summary: String {
        let counts =
            "\(records.moments) screen moments, \(records.transcriptSegments) transcript "
            + "segments, \(records.audioSegments.count) audio files, "
            + "\(records.videoSegments.count) video files and \(records.frames) frames"
        guard records.purged else {
            return "Removed \(counts). The text is gone from search, but scrubbing it from "
                + "the database file did not finish. Recall will finish it later." + digestNote
                + backupNote
        }
        return "Deleted \(counts)." + digestNote + backupNote
    }

    var digestNote: String {
        var note = ""
        if !digestsDeleted.isEmpty {
            let days = digestsDeleted.sorted().joined(separator: ", ")
            note +=
                digestsDeleted.count == 1
                ? " Also deleted the digest for \(days)." : " Also deleted the digests for \(days)."
        }
        if !plainDigestsDeleted.isEmpty {
            let days = plainDigestsDeleted.sorted().joined(separator: ", ")
            note += " Also deleted the plain text copy of the digest for \(days)."
        }
        if !daysWithoutDigest.isEmpty {
            note +=
                " Recall will not write a digest on its own for "
                + daysWithoutDigest.joined(separator: ", ") + "."
        }
        return note
    }

    var backupNote: String {
        var note = ""
        if !records.backups.isEmpty {
            let count = records.backups.count
            note +=
                " Also deleted \(count) database \(count == 1 ? "copy" : "copies") from before "
                + "an upgrade, because a copy still holds what you deleted."
        }
        if !records.backupErrors.isEmpty {
            note +=
                " Could not delete a database copy from before an upgrade, and it still holds "
                + "what you deleted. Delete it by hand: "
                + records.backupErrors.joined(separator: "; ") + "."
        }
        return note
    }
}
