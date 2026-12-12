import Foundation

enum Schema {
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
    ]

    static var latestVersion: Int { migrations.count }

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
