import Foundation

/// The database tables and how to upgrade old files.
///
/// SQLite keeps a number called `user_version` in the file header. We use it
/// as the schema version. Version 0 means a brand new, empty file.
/// To change the schema later, add a new step to `migrations` and never edit
/// an old one, because people already have files made by the old steps.
///
/// Planned version 3 (milestone 2, GitHub issue #22): the visual record. It
/// will be one new string at the end of `migrations`, roughly:
///
///     CREATE TABLE frames (
///         id           INTEGER PRIMARY KEY,
///         captured_at  REAL NOT NULL,
///         display_id   INTEGER NOT NULL,
///         segment_file TEXT NOT NULL,     -- encrypted HEVC segment, ~5 minutes
///         offset_ms    INTEGER NOT NULL,  -- where the frame sits in that segment
///         moment_id    INTEGER REFERENCES moments(rowid) ON DELETE SET NULL
///     );
///     CREATE INDEX frames_by_time ON frames(captured_at);
///
/// `moment_id` points at the text moment captured at the same time, and
/// becomes NULL when that moment is deleted. It uses the integer `rowid`
/// instead of the `id` UUID text, which is smaller to store and index.
/// SQLite only acts on `ON DELETE SET NULL` after `PRAGMA foreign_keys = ON`,
/// which `Database` must turn on when this lands. The table is not created yet.
/// `migrationSlotTakesAnExtraStep` in the tests proves a step like this runs.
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
    ]

    /// The version a file has after every migration has run.
    static var latestVersion: Int { migrations.count }

    /// Brings the file up to date, one step at a time.
    ///
    /// `steps` is always `migrations` in the app. Tests pass a longer list to
    /// prove that adding a step upgrades an existing file.
    static func migrate(_ database: Database, steps: [String] = migrations) throws {
        var current = try version(of: database)
        guard current <= steps.count else {
            throw StorageError.unknownSchemaVersion(current)
        }
        while current < steps.count {
            let next = current + 1
            try database.inTransaction {
                try database.execute(steps[next - 1])
                try database.execute("PRAGMA user_version = \(next)")
            }
            current = next
        }
    }

    static func version(of database: Database) throws -> Int {
        let statement = try database.prepare("PRAGMA user_version")
        return try statement.step() ? statement.int(at: 0) : 0
    }
}
