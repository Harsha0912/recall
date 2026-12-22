import Foundation
import RecallCore

public struct DeletedRecords: Equatable, Sendable {
    public var moments: Int
    public var pins = 0
    public var transcriptSegments: Int
    public var frames: Int
    public var audioSegments: [AudioSegment]
    public var videoSegments: [VideoSegment]
    public var pendingFilesDeleted = 0
    public var copyFiles: [String] = []
    public var purged: Bool
    public var backups: [String] = []
    public var backupErrors: [String] = []

    public init(
        moments: Int = 0,
        transcriptSegments: Int = 0,
        frames: Int = 0,
        audioSegments: [AudioSegment] = [],
        videoSegments: [VideoSegment] = [],
        purged: Bool = false
    ) {
        self.moments = moments
        self.transcriptSegments = transcriptSegments
        self.frames = frames
        self.audioSegments = audioSegments
        self.videoSegments = videoSegments
        self.purged = purged
    }
}

extension RecallDatabase {
    var directory: URL { purgeMarker.deletingLastPathComponent() }

    public func deleteRecords(
        from start: Date,
        to end: Date,
        discardPendingIn folder: MediaFolder? = nil
    ) throws -> DeletedRecords {
        try deleteRecords(
            from: start,
            to: end,
            discardPendingIn: folder,
            removePending: PendingMediaRows.unlinkPending
        )
    }

    func deleteRecords(
        from start: Date,
        to end: Date,
        discardPendingIn folder: MediaFolder?,
        removePending: (URL) throws -> Bool
    ) throws -> DeletedRecords {
        guard start < end else { throw StorageError.invalidDeletionRange }
        var deleted = try inTransaction {
            var deleted = DeletedRecords()
            let framesBefore = try video.frameCount()
            let reach = try moments.earliest(overlapping: start, end)
            _ = try video.deleteFrames(from: start, to: end)
            deleted.videoSegments = try video.deleteSegments(from: start, to: end)
            deleted.moments = try moments.delete(from: start, to: end)
            deleted.transcriptSegments = try transcripts.delete(from: start, to: end)
            deleted.audioSegments = try audioSegments.delete(from: start, to: end)
            deleted.pins = try pins.delete(from: start, to: end)
            let copies = try reach.map(deleteCopies(madeSince:)) ?? DeletedCopies()
            deleted.moments += copies.moments
            deleted.videoSegments += copies.videoSegments
            deleted.copyFiles = copies.videoSegments.map(\.file)
            deleted.frames = framesBefore - (try video.frameCount())
            try BackupRetirement.enqueue(in: database, directory: directory)
            if let folder {
                let files = deleted.audioSegments.map(\.file) + deleted.videoSegments.map(\.file)
                deleted.pendingFilesDeleted = try PendingMediaRows.discard(
                    in: folder,
                    writtenSince: start,
                    before: end,
                    deleting: Set(files),
                    remove: removePending,
                    preserving: mediaFilePaths
                )
                for copy in copies.spans {
                    deleted.pendingFilesDeleted += try PendingMediaRows.discard(
                        in: folder,
                        writtenSince: copy.start,
                        before: copy.end.addingTimeInterval(CoverageLimits.maxSegmentSpan),
                        deleting: [],
                        remove: removePending,
                        preserving: mediaFilePaths
                    )
                }
            }
            return deleted
        }
        deleted.purged = (try? purgeDeletedContent()) ?? false
        if !deleted.purged {
            markPurgePending()
        }
        do {
            let result = try BackupRetirement.finish(in: database, directory: directory)
            deleted.backups = result.removed
            deleted.backupErrors = result.errors
        } catch {
            let failure = error as? BackupRetirement.Failure ?? .incomplete
            deleted.backupErrors = [failure.description]
        }
        return deleted
    }
}
