extension Schema {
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

    static let embeddingQueue = """
        CREATE TABLE embedding_queue (generation INTEGER NOT NULL);
        INSERT INTO embedding_queue (generation) VALUES (0);

        CREATE TRIGGER embedding_queue_after_moment_vector_delete
        AFTER DELETE ON moment_embeddings
        BEGIN
            UPDATE embedding_queue SET generation = generation + 1;
        END;

        CREATE TRIGGER embedding_queue_after_transcript_vector_delete
        AFTER DELETE ON transcript_embeddings
        BEGIN
            UPDATE embedding_queue SET generation = generation + 1;
        END;

        CREATE TRIGGER embedding_queue_after_moment_delete
        AFTER DELETE ON moments
        BEGIN
            UPDATE embedding_queue SET generation = generation + 1;
        END;

        CREATE TRIGGER embedding_queue_after_transcript_delete
        AFTER DELETE ON transcript_segments
        BEGIN
            UPDATE embedding_queue SET generation = generation + 1;
        END;

        CREATE TRIGGER embedding_queue_after_transcript_text_change
        AFTER UPDATE OF text ON transcript_segments
        WHEN old.text IS NOT new.text
        BEGIN
            UPDATE embedding_queue SET generation = generation + 1;
        END;
        """
}
