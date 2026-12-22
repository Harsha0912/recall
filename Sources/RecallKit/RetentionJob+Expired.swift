import Foundation
import RecallCore
import RecallStorage

extension RetentionJob {
    enum Step: Sendable { case localOnly, mediaList, media, copies, text, purge }

    static let mediaPerStep = 100
    static let textPerStep = 20
    static let mostDeletedFirst = 10

    private enum Recording {
        case audio(AudioSegment)
        case video(VideoSegment)

        var file: String {
            switch self {
            case .audio(let segment): segment.file
            case .video(let segment): segment.file
            }
        }

        var endedAt: Date {
            switch self {
            case .audio(let segment): segment.endedAt
            case .video(let segment): segment.endedAt
            }
        }
    }

    func deleteExpiredMedia(_ limits: Limits, into report: inout RetentionReport) -> Bool {
        var isDone = true
        var copies: Set<String> = []
        do {
            try beforeStep(.mediaList, 0)
            let expired = try expiredMedia(limits)
            copies = Set(expired.copies.map(\.file))
            let recordings =
                (expired.audio.map(Recording.audio)
                + (expired.video + expired.copies).map(Recording.video))
                .sorted { $0.endedAt < $1.endedAt }
            try deleteRecordings(recordings[...], into: &report)
        } catch {
            isDone = false
            note(error, during: "old audio and video", in: &report)
        }
        forgetCopies(report.videoSegments.map(\.file).filter(copies.contains), in: &report)
        report.audioSegments.sort { ($0.id ?? 0) < ($1.id ?? 0) }
        report.videoSegments.sort { ($0.id ?? 0) < ($1.id ?? 0) }
        return isDone
    }

    private func deleteRecordings(
        _ recordings: ArraySlice<Recording>,
        into report: inout RetentionReport
    ) throws {
        var left = recordings
        var size = 1
        var refused: Set<String> = []
        while !left.isEmpty {
            let step = left.prefix(size)
            do {
                let gone = try delete(step)
                left = left.dropFirst(step.count)
                size = Self.mediaPerStep
                report.frames += gone.frames
                for recording in gone.recordings { remove(recording, into: &report) }
            } catch  where Self.isDiskFull(error) {
                if size > 1 {
                    size = 1
                } else if deleteOldestFile(of: left, except: &refused, into: &report) {
                    report.deletedFirst += 1
                } else {
                    throw error
                }
            }
        }
    }

    private func delete(_ step: ArraySlice<Recording>) throws
        -> (recordings: [Recording], frames: Int)
    {
        try database.inTransaction {
            try beforeStep(.media, step.count)
            let framesBefore = try database.video.frameCount()
            let recordings = try step.compactMap { recording -> Recording? in
                switch recording {
                case .audio(let segment):
                    guard let id = segment.id else { return nil }
                    return try database.audioSegments.delete(id: id, matchingFile: segment.file)
                        .map(Recording.audio)
                case .video(let segment):
                    guard let id = segment.id else { return nil }
                    return try database.video.deleteSegment(id: id, matchingFile: segment.file)
                        .map(Recording.video)
                }
            }
            return (recordings, framesBefore - (try database.video.frameCount()))
        }
    }

    private func remove(_ recording: Recording, into report: inout RetentionReport) {
        switch recording {
        case .audio(let segment): report.audioSegments.append(segment)
        case .video(let segment): report.videoSegments.append(segment)
        }
        let file = recording.file
        do {
            let deletedEarly = try ReleasedMedia.forget(file, in: mediaFolder)
            let present = try FileManager.default.fileExists(
                atPath: mediaFolder.url(for: file).path
            )
            try mediaFolder.delete(file)
            if present || deletedEarly { report.filesDeleted += 1 }
            try removeFolderIfEmpty(containing: file)
        } catch {
            report.fileErrors.append("\(file): \(error)")
        }
    }

    private func deleteOldestFile(
        of left: ArraySlice<Recording>,
        except refused: inout Set<String>,
        into report: inout RetentionReport
    ) -> Bool {
        guard report.deletedFirst < Self.mostDeletedFirst,
            !GoogleDriveSwitch.isOn(in: mediaFolder.dataDirectory)
        else { return false }
        for recording in left
        where !refused.contains(recording.file) && !isKeptOnThisMacOnly(recording) {
            do {
                if try ReleasedMedia.release(recording.file, in: mediaFolder) { return true }
            } catch {
                refused.insert(recording.file)
                report.fileErrors.append("\(recording.file): \(error)")
            }
        }
        return false
    }

    private func isKeptOnThisMacOnly(_ recording: Recording) -> Bool {
        guard case .video(let segment) = recording,
            let path = CoverageFiles.localPath(forWitness: segment.file),
            let url = try? CoverageFiles(dataDirectory: mediaFolder.dataDirectory).folder
                .url(for: path)
        else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func deleteExpiredText(_ limits: Limits, into report: inout RetentionReport)
        -> (isDone: Bool, isPurged: Bool)
    {
        guard let cutoff = limits.text else {
            _ = try? database.purgeDeletedContent(textDeleted: false)
            return (true, true)
        }
        var isDone = true
        do {
            do {
                try deleteText(before: cutoff, limits, into: &report)
            } catch  where Self.isDiskFull(error) {
                try deleteTextInSmallSteps(before: cutoff, limits, into: &report)
            }
        } catch {
            isDone = false
            note(error, during: "old text", in: &report)
        }
        return (isDone, purge(textDeleted: report.textRecords > 0))
    }

    private func purge(textDeleted: Bool) -> Bool {
        let purged = try? {
            try beforeStep(.purge, 0)
            return try database.purgeDeletedContent(textDeleted: textDeleted)
        }()
        return !textDeleted || purged == true
    }

    func finishPurge() { _ = purge(textDeleted: !database.hasPendingPurge) }

    private func deleteText(
        before cutoff: Date,
        _ limits: Limits,
        into report: inout RetentionReport
    ) throws {
        let expired = try database.inTransaction {
            try beforeStep(.text, .max)
            let expired = try database.deleteTextWithCopies(
                before: cutoff,
                copiesBefore: limits.copyText
            )
            if expired.records > 0 { try database.markPurgePending() }
            return expired
        }
        report.textRecords += expired.records
        removeCopies(expired.videoSegments, into: &report)
    }

    private func deleteTextInSmallSteps(
        before cutoff: Date,
        _ limits: Limits,
        into report: inout RetentionReport
    ) throws {
        let copies = try database.inTransaction {
            try beforeStep(.copies, 0)
            let copies = try database.deleteCopiesOfOldText(
                before: cutoff,
                copiesBefore: limits.copyText
            )
            if copies.records > 0 { try database.markPurgePending() }
            return copies
        }
        report.textRecords += copies.records
        removeCopies(copies.videoSegments, into: &report)
        while let end = try database.textRecordTime(oldestPlus: Self.textPerStep), end < cutoff {
            let deleted = try database.inTransaction {
                try beforeStep(.text, Self.textPerStep)
                let deleted =
                    try database.moments.delete(from: .distantPast, to: end)
                    + database.transcripts.delete(from: .distantPast, to: end)
                if deleted > 0 { try database.markPurgePending() }
                return deleted
            }
            guard deleted > 0 else { break }
            report.textRecords += deleted
        }
        try deleteText(before: cutoff, limits, into: &report)
    }

    private func removeCopies(_ copies: [VideoSegment], into report: inout RetentionReport) {
        for copy in copies { remove(.video(copy), into: &report) }
        forgetCopies(copies.map(\.file), in: &report)
    }

    private func forgetCopies(_ files: [String], in report: inout RetentionReport) {
        do {
            try DriveForgetList.addIfEnabled(files, in: mediaFolder.dataDirectory)
        } catch {
            report.fileErrors.append("copies on Google Drive: \(error)")
        }
    }

    private func note(_ error: any Error, during step: String, in report: inout RetentionReport) {
        report.problems.append("\(step): \(error)")
        if Self.isDiskFull(error) { report.ranOutOfSpace = true }
    }

    public static func isDiskFull(_ error: any Error) -> Bool {
        if (error as? StorageError)?.isDiskFull == true { return true }
        let failure = error as NSError
        return failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOSPC)
            || failure.domain == NSCocoaErrorDomain
                && failure.code == CocoaError.fileWriteOutOfSpace.rawValue
    }
}
