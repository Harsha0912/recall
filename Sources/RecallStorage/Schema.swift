import Foundation

/// The database tables and how to upgrade old files.
///
/// SQLite keeps a number called `user_version` in the file header. We use it
/// as the schema version. Version 0 means a brand new, empty file.
/// To change the schema later, add a new step to `migrations` and never edit
/// an old one, because people already have files made by the old steps.
///
/// Version 3 (milestone 2) adds the media tables: audio and video segment
/// files, transcript text with its own search index, and frames that point
/// into a video segment. The SQL is in `Schema+Media.swift`.
///
/// Version 4 (milestone 2, meaning search) adds the vectors for moments and
/// transcript segments. The SQL is in `Schema+Embeddings.swift`.
///
/// Foreign keys (`REFERENCES ... ON DELETE`) only work because `Database`
/// turns on `PRAGMA foreign_keys` for every connection.
enum Schema {
    static let migrations: [String] = [
        // Version 1: moments plus a full-text index over them.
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
        // Version 2: when a moment last grew. The update trigger above keeps
        // the search index in sync when the text of a row changes.
        "ALTER TABLE moments ADD COLUMN updated_at REAL;",
        // Version 3: audio, transcripts, video segments and frames.
        mediaTables,
        // Version 4: vectors for meaning search.
        embeddingTables,
    ]

    /// The version a file has after every migration has run.
    static var latestVersion: Int { migrations.count }

    /// Brings the file up to date, one step at a time.
    ///
    /// Each step reads the version again after BEGIN IMMEDIATE, which holds
    /// the write lock. If another connection already ran that step while we
    /// waited, we see its new version and skip the step instead of failing
    /// with "table already exists".
    ///
    /// `steps` is always `migrations` in the app. Tests pass a longer list to
    /// prove that adding a step upgrades an existing file.
    static func migrate(_ database: Database, steps: [String] = migrations) throws {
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
                try database.execute(steps[found])
                try database.execute("PRAGMA user_version = \(found + 1)")
                return found + 1
            }
        }
    }

    static func version(of database: Database) throws -> Int {
        let statement = try database.prepare("PRAGMA user_version")
        return try statement.step() ? statement.int(at: 0) : 0
    }
}
