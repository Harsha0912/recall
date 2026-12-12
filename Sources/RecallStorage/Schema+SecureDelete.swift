extension Schema {
    static let searchIndexes = ["moments_fts", "transcripts_fts"]

    static func useSecureDelete(_ database: Database) throws {
        for index in searchIndexes {
            let check = try database.prepare(
                "SELECT 1 FROM \(index)_config WHERE k = 'secure-delete' AND v = 1"
            )
            guard try !check.step() else { continue }
            try database.execute(
                """
                INSERT INTO \(index)(\(index), rank) VALUES ('secure-delete', 1);
                INSERT INTO \(index)(\(index)) VALUES ('optimize');
                """
            )
        }
    }
}
