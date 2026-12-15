import Foundation

package enum Schema {
    static let migrations: [String] = [
        """
        CREATE TABLE moments (
            rowid        INTEGER PRIMARY KEY,
            id           TEXT NOT NULL UNIQUE,
            timestamp    REAL NOT NULL,
            app_name     TEXT NOT NULL,
            bundle_id    TEXT NOT NULL,
            window_title TEXT NOT NULL,
            url          TEXT,
            text         TEXT NOT NULL,
            source       TEXT NOT NULL
        );
        CREATE INDEX moments_by_time ON moments(timestamp);

        -- External-content FTS5 table: it indexes the moments table without
        -- storing a second copy of the text. The triggers keep it in sync.
        CREATE VIRTUAL TABLE moments_fts USING fts5(
            text, window_title, app_name, url,
            content = 'moments',
            content_rowid = 'rowid',
            tokenize = 'unicode61 remove_diacritics 2'
        );

        CREATE TRIGGER moments_after_insert AFTER INSERT ON moments BEGIN
            INSERT INTO moments_fts(rowid, text, window_title, app_name, url)
            VALUES (new.rowid, new.text, new.window_title, new.app_name, new.url);
        END;

        CREATE TRIGGER moments_after_delete AFTER DELETE ON moments BEGIN
            INSERT INTO moments_fts(moments_fts, rowid, text, window_title, app_name, url)
            VALUES ('delete', old.rowid, old.text, old.window_title, old.app_name, old.url);
        END;

        CREATE TRIGGER moments_after_update AFTER UPDATE ON moments BEGIN
            INSERT INTO moments_fts(moments_fts, rowid, text, window_title, app_name, url)
            VALUES ('delete', old.rowid, old.text, old.window_title, old.app_name, old.url);
            INSERT INTO moments_fts(rowid, text, window_title, app_name, url)
            VALUES (new.rowid, new.text, new.window_title, new.app_name, new.url);
        END;
        """,
        "ALTER TABLE moments ADD COLUMN updated_at REAL;",
        mediaTables,
        embeddingTables,
        embeddingQueue,
        sharedText,
        secureDelete,
        "CREATE TABLE away (started_at REAL NOT NULL, ended_at REAL NOT NULL);",
        """
        CREATE TABLE pins (
            id    INTEGER PRIMARY KEY,
            time  REAL NOT NULL,
            app   TEXT NOT NULL,
            title TEXT NOT NULL,
            url   TEXT,
            note  TEXT
        );
        CREATE INDEX pins_by_time ON pins(time);
        """,
        "ALTER TABLE pins ADD COLUMN bundle_id TEXT;",
        "CREATE TABLE drive_removals (file TEXT PRIMARY KEY NOT NULL, request_id TEXT NOT NULL UNIQUE);",
    ]

    package static var latestVersion: Int { migrations.count }

    static let sharedTextVersion = 6
    static let indexBatch: Int64 = 1_000

    static func migrate(
        _ database: Database,
        steps: [String] = migrations,
        progress: (UpgradeProgress) -> Void = { _ in }
    ) throws {
        var current = try version(of: database)
        guard current <= steps.count else {
            throw StorageError.unknownSchemaVersion(current)
        }
        while current < steps.count {
            current = try database.inTransaction {
                let found = try version(of: database)
                guard found <= steps.count else {
                    throw StorageError.unknownSchemaVersion(found)
                }
                guard found < steps.count else { return found }
                let hasSharedText =
                    try found + 1 == sharedTextVersion && hasTable("text_blocks", in: database)
                try database.execute(hasSharedText ? embeddingQueue : steps[found])
                if found + 1 == sharedTextVersion, !hasSharedText {
                    try fillMomentIndex(database) { done, total in
                        progress(UpgradeProgress(toVersion: found + 1, done: done, total: total))
                    }
                }
                try database.execute("PRAGMA user_version = \(found + 1)")
                return found + 1
            }
        }
    }

    static func fillMomentIndex(_ database: Database, progress: (Int, Int) -> Void) throws {
        let bounds = try database.prepare("SELECT count(*), min(rowid), max(rowid) FROM moments")
        guard try bounds.step(), bounds.int(at: 0) > 0 else { return }
        let total = bounds.int(at: 0)
        var low = bounds.int64(at: 1)
        let high = bounds.int64(at: 2)
        let insert = try database.prepare(
            """
            INSERT INTO moments_fts(rowid, text, window_title, app_name, url)
            SELECT moment_rowid, text, window_title, app_name, url
            FROM moment_texts WHERE moment_rowid BETWEEN ?1 AND ?2
            """
        )
        var done = 0
        progress(done, total)
        while low <= high {
            try insert.reset()
            try insert.bind(low, at: 1)
            try insert.bind(low + indexBatch - 1, at: 2)
            _ = try insert.step()
            done += database.changes
            progress(done, total)
            low += indexBatch
        }
    }

    static func hasTable(_ name: String, in database: Database) throws -> Bool {
        let statement = try database.prepare(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?"
        )
        try statement.bind(name, at: 1)
        return try statement.step()
    }

    static func version(of database: Database) throws -> Int {
        let statement = try database.prepare("PRAGMA user_version")
        return try statement.step() ? statement.int(at: 0) : 0
    }
}
