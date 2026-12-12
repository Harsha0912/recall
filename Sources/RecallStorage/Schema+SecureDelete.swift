extension Schema {
    static let searchIndexes = ["moments_fts", "transcripts_fts"]

    static let secureDelete = searchIndexes.map { index in
        """
        INSERT INTO \(index)(\(index), rank) VALUES ('secure-delete', 1);
        INSERT INTO \(index)(\(index)) VALUES ('optimize');
        """
    }.joined(separator: "\n")
}
