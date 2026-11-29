extension Schema {
    /// Schema version 4: the vectors meaning search compares.
    ///
    /// One row per chunk of text. `vector` holds the numbers as 16-bit
    /// floats, which halves the file size and does not change which results
    /// come first. `model` names the model that made the vector, because
    /// vectors from two models cannot be compared.
    ///
    /// The vectors sit inside the SQLCipher file, so they are encrypted like
    /// the text they came from. The database keeps them in step on its own:
    /// - deleting a moment or a transcript segment deletes its vectors
    ///   (`ON DELETE CASCADE`), so "delete the last 5 minutes" leaves none;
    /// - changing the text of a row deletes its vectors (the triggers), so
    ///   the indexer sees the row as new and embeds the new text.
    static let embeddingTables = """
        CREATE TABLE moment_embeddings (
            moment_rowid INTEGER NOT NULL REFERENCES moments(rowid) ON DELETE CASCADE,
            model        TEXT NOT NULL,
            chunk        INTEGER NOT NULL,
            vector       BLOB NOT NULL,
            PRIMARY KEY (moment_rowid, model, chunk)
        );

        CREATE TABLE transcript_embeddings (
            transcript_id INTEGER NOT NULL
                REFERENCES transcript_segments(id) ON DELETE CASCADE,
            model         TEXT NOT NULL,
            chunk         INTEGER NOT NULL,
            vector        BLOB NOT NULL,
            PRIMARY KEY (transcript_id, model, chunk)
        );

        CREATE TRIGGER moment_embeddings_after_text_change
        AFTER UPDATE OF text, window_title ON moments
        WHEN old.text IS NOT new.text OR old.window_title IS NOT new.window_title
        BEGIN
            DELETE FROM moment_embeddings WHERE moment_rowid = old.rowid;
        END;

        CREATE TRIGGER transcript_embeddings_after_text_change
        AFTER UPDATE OF text, speaker ON transcript_segments
        WHEN old.text IS NOT new.text OR old.speaker IS NOT new.speaker
        BEGIN
            DELETE FROM transcript_embeddings WHERE transcript_id = old.id;
        END;
        """
}
