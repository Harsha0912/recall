import Foundation

struct DeletedRows: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable {
        var id: Int64
        var time: Double
    }

    struct Emptied: Codable, Equatable, Sendable {
        var id: String
        var time: Double
        var end: Double?
    }

    var moments: [String] = []
    var emptied: [Emptied] = []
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
        let rows = Result { try read(outside: start, end) }
        try database.execute(Self.stop)
        return try rows.get()
    }

    private func read(outside start: Date, _ end: Date) throws -> DeletedRows {
        var rows = DeletedRows()
        do {
            let gone = try database.prepare(
                """
                SELECT kind, key, time FROM backup_gone
                WHERE kind != 'emptied' AND CASE kind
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
        rows.emptied = try Self.emptied(in: database)
        rows.keptMoments = try MomentStore(database: database).ids(touching: start, end)
        return rows
    }

    private static func emptied(in database: Database) throws -> [DeletedRows.Emptied] {
        let left = try database.prepare(
            """
            SELECT id, timestamp, updated_at FROM moments
            WHERE id IN (SELECT key FROM backup_gone WHERE kind = 'emptied')
            """
        )
        var rows: [DeletedRows.Emptied] = []
        while try left.step() {
            rows.append(
                DeletedRows.Emptied(
                    id: try text(left, at: 0),
                    time: left.double(at: 1),
                    end: left.isNull(at: 2) ? nil : left.double(at: 2)
                )
            )
        }
        return rows
    }

    private static func text(_ statement: Statement, at column: Int32 = 1) throws -> String {
        guard let key = statement.string(at: column) else {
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
        CREATE TEMP TRIGGER backup_gone_emptied AFTER UPDATE ON main.moments
        WHEN \(EmptiedPage.sql("NEW")) BEGIN
            INSERT INTO backup_gone VALUES ('emptied', NEW.id, NEW.timestamp, NULL, NULL);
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
        "DROP TRIGGER temp.backup_gone_frames; DROP TRIGGER temp.backup_gone_emptied;"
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
        guard !automatic, mayHaveBackupLine else { return try delete() }
        let watch = Result { try database.inWriteScope { try DeletionWatch(in: database) } }
        var deleted = try delete()
        try record(
            Result { try watch.get().finish(outside: start, end) },
            from: start,
            to: end
        )
        deleted.backupRemovalPending = true
        deleted.backupCannotBeReached = database.hasDamagedBackupTables
        return deleted
    }

    func replay(_ deletion: BackupDeletion) throws {
        let (start, end) = deletion.range
        try inTransaction {
            let emptied = try deletion.rows.emptied.filter(moments.holds)
            let kept = Set(deletion.rows.keptMoments + emptied.map(\.id))
            let inside = try moments.ids(touching: start, end).filter { !kept.contains($0) }
            let shownFrom = [
                try moments.earliestOriginal(
                    of: deletion.rows.moments + inside + emptied.map(\.id)
                ),
                try earliestRecording(overlapping: start, end),
            ].compactMap(\.self).min()
            if let shownFrom { _ = try deleteCopies(from: shownFrom, to: .distantFuture) }
            try removeVideo(ofCopies: deletion.rows.moments + inside)
            try remove(deletion.rows)
            _ = try video.deleteFrames(from: start, to: end)
            _ = try video.deleteSegments(from: start, to: end)
            try moments.delete(inside)
            for page in emptied { try moments.empty(page) }
            try moments.cutAway(from: start, to: end)
            _ = try transcripts.delete(from: start, to: end)
            _ = try audioSegments.delete(from: start, to: end)
            _ = try pins.delete(from: start, to: end)
        }
        guard try deletion.namesOnlyItsRows || purgeDeletedContent() else {
            throw HistoryBackupError.deletionUnfinished
        }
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
                UNION ALL SELECT min(time) FROM pins WHERE time >= ?1 AND time < ?2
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

    func holds(_ page: DeletedRows.Emptied) throws -> Bool {
        let find = try database.prepare("SELECT 1 FROM moments WHERE id = ? AND timestamp = ?")
        try find.bind(page.id, at: 1)
        try find.bind(page.time as Double?, at: 2)
        return try find.step()
    }

    func empty(_ page: DeletedRows.Emptied) throws {
        guard let id = UUID(uuidString: page.id) else {
            throw StorageError.corruptRow("emptied page")
        }
        try empty(id, endingAt: page.end.map(Date.init(timeIntervalSince1970:)))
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
