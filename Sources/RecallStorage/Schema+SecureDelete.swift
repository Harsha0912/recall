extension Schema {
    static let searchIndexes = ["moments_fts", "transcripts_fts"]

    static let secureDelete = searchIndexes.map { index in
        """
        INSERT INTO \(index)(\(index), rank) VALUES ('secure-delete', 1);
        INSERT INTO \(index)(\(index)) VALUES ('optimize');
        """
    }.joined(separator: "\n")
}

extension Schema {
    static func scrubFreePagesOnce(_ database: Database) {
        try? database.locked {
            try database.execute(
                "CREATE TABLE IF NOT EXISTS free_pages_scrubbed (at REAL NOT NULL)"
            )
            guard try !hasScrubbedFreePages(database) else { return }
            try database.execute("VACUUM")
            try database.execute(
                "INSERT INTO free_pages_scrubbed (at) VALUES (CAST(strftime('%s', 'now') AS REAL))"
            )
            try database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    private static func hasScrubbedFreePages(_ database: Database) throws -> Bool {
        let statement = try database.prepare("SELECT 1 FROM free_pages_scrubbed LIMIT 1")
        return try statement.step()
    }
}
