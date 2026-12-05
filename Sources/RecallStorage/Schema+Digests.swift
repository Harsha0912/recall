extension Schema {
    static let digestTables = """
        CREATE TABLE digests (
            day        TEXT PRIMARY KEY,
            started_at REAL NOT NULL,
            ended_at   REAL NOT NULL,
            markdown   TEXT NOT NULL,
            model      TEXT NOT NULL,
            note       TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL
        );
        CREATE INDEX digests_by_time ON digests(started_at, ended_at);
        """
}
