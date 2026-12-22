import Foundation

struct DeletedRows: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable {
        var id: Int64
        var time: Double
    }

    var moments: [String] = []
    var keptMoments: [String] = []
    var video: [String] = []
    var audio: [String] = []
    var pins: [Row] = []
    var transcripts: [Row] = []
    var unlinkedFrames: [Row] = []
}

struct DeletionWatch {
    private let database: Database

    init(in database: Database) throws {
        self.database = database
        try database.execute(Self.start)
    }

    func finish(outside start: Date, _ end: Date) throws -> DeletedRows {
        var rows = DeletedRows()
        do {
            let gone = try database.prepare(
                """
                SELECT kind, key, time FROM backup_gone
                WHERE CASE kind
                    WHEN 'frame' THEN EXISTS (SELECT 1 FROM moments WHERE rowid = moment)
                    ELSE time <= ?1 OR time >= ?2 OR ended <= ?1
                END
                """
            )
            try TimeRange.bind(start, end, to: gone)
            while try gone.step() {
                switch gone.string(at: 0) {
                case "moment": rows.moments.append(try Self.text(gone))
                case "video": rows.video.append(try Self.text(gone))
                case "audio": rows.audio.append(try Self.text(gone))
                case "pin": rows.pins.append(Self.row(gone))
                case "transcript": rows.transcripts.append(Self.row(gone))
                case "frame": rows.unlinkedFrames.append(Self.row(gone))
                default: throw StorageError.corruptRow("deleted row")
                }
            }
        }
        rows.keptMoments = try Self.kept(in: database, between: start, end)
        try database.execute(Self.stop)
        return rows
    }

    private static func kept(in database: Database, between start: Date, _ end: Date) throws
        -> [String]
    {
        let left = try database.prepare(
            "SELECT id FROM moments WHERE timestamp > ?1 AND timestamp < ?2"
        )
        try TimeRange.bind(start, end, to: left)
        var ids: [String] = []
        while try left.step() { ids.append(left.string(at: 0) ?? "") }
        return ids
    }

    private static func text(_ statement: Statement) throws -> String {
        guard let key = statement.string(at: 1) else {
            throw StorageError.corruptRow("deleted row")
        }
        return key
    }

    private static func row(_ statement: Statement) -> DeletedRows.Row {
        DeletedRows.Row(id: statement.int64(at: 1), time: statement.double(at: 2))
    }

    private static let watched = [
        ("moments", "moment", "id", "timestamp", "NULL"),
        ("video_segments", "video", "file", "started_at", "OLD.ended_at"),
        ("audio_segments", "audio", "file", "started_at", "OLD.ended_at"),
        ("pins", "pin", "id", "time", "NULL"),
        ("transcript_segments", "transcript", "id", "started_at", "OLD.ended_at"),
    ]

    private static let start =
        """
        CREATE TEMP TABLE backup_gone (
            kind TEXT NOT NULL, key, time REAL NOT NULL, ended REAL, moment INTEGER
        );
        CREATE TEMP TRIGGER backup_gone_frames AFTER UPDATE OF moment_rowid ON main.frames
        WHEN OLD.moment_rowid IS NOT NULL AND NEW.moment_rowid IS NULL BEGIN
            INSERT INTO backup_gone
            VALUES ('frame', OLD.id, OLD.captured_at, NULL, OLD.moment_rowid);
        END;
        """
        + watched.map { table, kind, key, time, ended in
            """
            CREATE TEMP TRIGGER backup_gone_\(table) AFTER DELETE ON main.\(table) BEGIN
                INSERT INTO backup_gone
                VALUES ('\(kind)', OLD.\(key), OLD.\(time), \(ended), NULL);
            END;
            """
        }.joined()

    private static let stop =
        "DROP TRIGGER temp.backup_gone_frames;"
        + watched.map { "DROP TRIGGER temp.backup_gone_\($0.0);" }.joined()
        + "DROP TABLE temp.backup_gone;"
}

extension RecallDatabase {
    func recordingForBackup(
        from start: Date,
        to end: Date,
        unless automatic: Bool,
        _ delete: () throws -> DeletedRecords
    ) throws -> DeletedRecords {
        try inTransaction {
            guard !automatic, let line = try BackupLine.read(from: database) else {
                return try delete()
            }
            let watch = try DeletionWatch(in: database)
            var deleted = try delete()
            try saveDeletion(
                BackupDeletion(
                    line: line.id,
                    number: line.deletions + 1,
                    start: start.timeIntervalSince1970,
                    end: end.timeIntervalSince1970,
                    rows: try watch.finish(outside: start, end)
                )
            )
            deleted.backupRemovalPending = true
            return deleted
        }
    }

    func replay(_ deletion: BackupDeletion) throws {
        let (start, end) = deletion.range
        try inTransaction {
            let kept = Set(deletion.rows.keptMoments)
            let inside = try moments.ids(touching: start, end).filter { !kept.contains($0) }
            let shownFrom = [
                try moments.earliestOriginal(of: deletion.rows.moments + inside),
                try earliestRecording(overlapping: start, end),
            ].compactMap(\.self).min()
            if let shownFrom { _ = try deleteCopies(from: shownFrom, to: .distantFuture) }
            try removeVideo(ofCopies: deletion.rows.moments + inside)
            try remove(deletion.rows)
            _ = try video.deleteFrames(from: start, to: end)
            _ = try video.deleteSegments(from: start, to: end)
            try moments.delete(inside)
            try moments.cutAway(from: start, to: end)
            _ = try transcripts.delete(from: start, to: end)
            _ = try audioSegments.delete(from: start, to: end)
            _ = try pins.delete(from: start, to: end)
        }
        guard try purgeDeletedContent() else { throw HistoryBackupError.deletionUnfinished }
    }

    private func earliestRecording(overlapping start: Date, _ end: Date) throws -> Date? {
        let find = try database.prepare(
            """
            SELECT min(first) FROM (
                SELECT min(started_at) AS first FROM transcript_segments
                    WHERE \(TimeRange.overlapsSQL)
                UNION ALL SELECT min(started_at) FROM video_segments
                    WHERE \(TimeRange.overlapsSQL)
                UNION ALL SELECT min(started_at) FROM audio_segments
                    WHERE \(TimeRange.overlapsSQL)
            )
            """
        )
        try TimeRange.bind(start, end, to: find)
        guard try find.step(), !find.isNull(at: 0) else { return nil }
        return find.date(at: 0)
    }

    private func removeVideo(ofCopies ids: [String]) throws {
        let delete = try database.prepare(
            """
            DELETE FROM video_segments WHERE id IN (
                SELECT frames.video_segment_id FROM frames
                JOIN moments ON moments.rowid = frames.moment_rowid
                WHERE moments.id = ? AND NOT (\(MomentStore.originalSQL("moments.")))
            )
            """
        )
        for id in ids {
            try delete.reset()
            try delete.bind(id, at: 1)
            _ = try delete.step()
        }
    }

    private func remove(_ rows: DeletedRows) throws {
        try moments.delete(rows.moments)
        for (sql, keys) in [
            ("DELETE FROM video_segments WHERE file = ?", rows.video),
            ("DELETE FROM audio_segments WHERE file = ?", rows.audio),
        ] {
            let statement = try database.prepare(sql)
            for key in keys {
                try statement.reset()
                try statement.bind(key, at: 1)
                _ = try statement.step()
            }
        }
        for (sql, rows) in [
            ("DELETE FROM pins WHERE id = ? AND time = ?", rows.pins),
            ("DELETE FROM transcript_segments WHERE id = ? AND started_at = ?", rows.transcripts),
            (
                "UPDATE frames SET moment_rowid = NULL WHERE id = ? AND captured_at = ?",
                rows.unlinkedFrames
            ),
        ] {
            let statement = try database.prepare(sql)
            for row in rows {
                try statement.reset()
                try statement.bind(row.id, at: 1)
                try statement.bind(row.time as Double?, at: 2)
                _ = try statement.step()
            }
        }
    }
}

extension MomentStore {
    func ids(touching start: Date, _ end: Date) throws -> [String] {
        try database.locked {
            let found = try database.prepare(
                """
                SELECT id FROM moments
                WHERE (\(Self.overlapsSQL)) OR (timestamp > ?1 AND timestamp < ?2)
                """
            )
            try TimeRange.bind(start, end, to: found)
            var ids: [String] = []
            while try found.step() { ids.append(found.string(at: 0) ?? "") }
            return ids
        }
    }

    func earliestOriginal(of ids: [String]) throws -> Date? {
        try database.locked {
            let find = try database.prepare(
                "SELECT timestamp FROM moments WHERE id = ? AND \(Self.originalSQL(""))"
            )
            var earliest: Date?
            for id in ids {
                try find.reset()
                try find.bind(id, at: 1)
                guard try find.step() else { continue }
                earliest = min(earliest ?? .distantFuture, find.date(at: 0))
            }
            return earliest
        }
    }

    func delete(_ ids: [String]) throws {
        try database.locked {
            let delete = try database.prepare("DELETE FROM moments WHERE id = ?")
            for id in ids {
                try delete.reset()
                try delete.bind(id, at: 1)
                _ = try delete.step()
            }
        }
    }
}
