import Foundation

public struct DeletedRecords: Equatable, Sendable {
    public var moments: Int
    public var transcriptSegments: Int
    public var frames: Int
    public var audioSegments: [AudioSegment]
    public var videoSegments: [VideoSegment]
    public var pendingFilesDeleted = 0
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
        try deleteRecords(from: start, to: end, discardPendingIn: folder, queueDriveRemoval: false)
    }

    package func deleteRecords(
        from start: Date,
        to end: Date,
        discardPendingIn folder: MediaFolder?,
        queueDriveRemoval: Bool
    ) throws -> DeletedRecords {
        try deleteRecords(
            from: start,
            to: end,
            discardPendingIn: folder,
            queueDriveRemoval: queueDriveRemoval,
            removePending: PendingMediaRows.unlinkPending
        )
    }

    func deleteRecords(
        from start: Date,
        to end: Date,
        discardPendingIn folder: MediaFolder?,
        queueDriveRemoval: Bool = false,
        removePending: (URL) throws -> Bool
    ) throws -> DeletedRecords {
        guard start < end else { throw StorageError.invalidDeletionRange }
        var deleted = try inTransaction {
            var deleted = DeletedRecords()
            let framesBefore = try video.frameCount()
            _ = try video.deleteFrames(from: start, to: end)
            deleted.videoSegments = try video.deleteSegments(from: start, to: end)
            deleted.frames = framesBefore - (try video.frameCount())
            deleted.moments = try moments.delete(from: start, to: end)
            deleted.transcriptSegments = try transcripts.delete(from: start, to: end)
            deleted.audioSegments = try audioSegments.delete(from: start, to: end)
            try pins.delete(from: start, to: end)
            let files = deleted.audioSegments.map(\.file) + deleted.videoSegments.map(\.file)
            if queueDriveRemoval && !files.isEmpty {
                guard try Set(files).isDisjoint(with: mediaFilePaths()) else {
                    throw StorageError.corruptRow("shared media path")
                }
                let insert = try database.prepare(
                    "INSERT OR REPLACE INTO drive_removals (file, request_id) VALUES (?, ?)"
                )
                for file in files {
                    guard !file.isEmpty, !file.utf8.contains(0) else {
                        throw StorageError.corruptRow("invalid media path")
                    }
                    try insert.reset()
                    try insert.bind(file, at: 1)
                    try insert.bind(UUID().uuidString, at: 2)
                    _ = try insert.step()
                }
            }
            if let folder {
                deleted.pendingFilesDeleted = try PendingMediaRows.discard(
                    in: folder,
                    writtenSince: start,
                    before: end,
                    deleting: Set(files),
                    remove: removePending,
                    preserving: mediaFilePaths
                )
            }
            return deleted
        }
        deleted.purged = (try? purgeDeletedContent()) ?? false
        if !deleted.purged {
            markPurgePending()
        }
        let backups = DatabaseUpgrade.removeAllBackups(in: directory)
        deleted.backups = backups.removed
        deleted.backupErrors = backups.errors
        return deleted
    }
}

extension RecallDatabase {
    package func pendingDriveRemovals() throws -> [String: String] {
        try database.locked {
            let rows = try database.prepare("SELECT file, request_id FROM drive_removals")
            var pending: [String: String] = [:]
            while try rows.step() {
                guard let file = rows.string(at: 0), let id = rows.string(at: 1),
                    pending.updateValue(id, forKey: file) == nil
                else { throw StorageError.corruptRow("drive removal") }
            }
            if !pending.isEmpty, try !Set(pending.keys).isDisjoint(with: mediaFilePaths()) {
                throw StorageError.corruptRow("restored media path")
            }
            return pending
        }
    }

    package func acknowledgeDriveRemovals(_ handled: [String: String]) throws {
        guard !handled.isEmpty else { return }
        try inTransaction {
            let remove = try database.prepare(
                "DELETE FROM drive_removals WHERE file = ? AND request_id = ?"
            )
            for (file, id) in handled {
                try remove.reset()
                try remove.bind(file, at: 1)
                try remove.bind(id, at: 2)
                _ = try remove.step()
            }
        }
    }
}
