extension Schema {
    static func momentText(_ alias: String) -> String {
        """
        (\(alias).text || coalesce((SELECT group_concat(b.text, '' ORDER BY mb.position)
            FROM moment_blocks AS mb JOIN text_blocks AS b ON b.id = mb.block_id
            WHERE mb.moment_rowid = \(alias).rowid), ''))
        """
    }

    static let sharedText = """
        CREATE TABLE text_blocks (
            id   INTEGER PRIMARY KEY,
            hash INTEGER NOT NULL,
            text TEXT NOT NULL
        );
        CREATE INDEX text_blocks_by_hash ON text_blocks(hash);

        CREATE TABLE moment_blocks (
            moment_rowid INTEGER NOT NULL REFERENCES moments(rowid) ON DELETE CASCADE,
            position     INTEGER NOT NULL,
            block_id     INTEGER NOT NULL REFERENCES text_blocks(id),
            PRIMARY KEY (moment_rowid, position)
        ) WITHOUT ROWID;
        CREATE INDEX moment_blocks_by_block ON moment_blocks(block_id);

        CREATE TRIGGER text_blocks_release AFTER DELETE ON moment_blocks
        WHEN NOT EXISTS (SELECT 1 FROM moment_blocks WHERE block_id = old.block_id)
        BEGIN
            DELETE FROM text_blocks WHERE id = old.block_id;
        END;

        CREATE VIEW moment_texts AS
        SELECT m.rowid AS moment_rowid, \(momentText("m")) AS text,
               m.window_title, m.app_name, m.url
        FROM moments AS m;

        DROP TRIGGER moments_after_insert;
        DROP TRIGGER moments_after_delete;
        DROP TRIGGER moments_after_update;
        DROP TABLE moments_fts;
        CREATE VIRTUAL TABLE moments_fts USING fts5(
            text, window_title, app_name, url,
            content = 'moment_texts',
            content_rowid = 'moment_rowid',
            tokenize = 'unicode61 remove_diacritics 2'
        );

        CREATE TRIGGER moments_after_insert AFTER INSERT ON moments WHEN new.text != '' BEGIN
            INSERT INTO moments_fts(rowid, text, window_title, app_name, url)
            VALUES (new.rowid, new.text, new.window_title, new.app_name, new.url);
        END;

        CREATE TRIGGER moments_before_delete BEFORE DELETE ON moments BEGIN
            INSERT INTO moments_fts(moments_fts, rowid, text, window_title, app_name, url)
            SELECT 'delete', moment_rowid, text, window_title, app_name, url
            FROM moment_texts WHERE moment_rowid = old.rowid;
        END;

        DROP TRIGGER moment_embeddings_after_text_change;
        CREATE TRIGGER moment_embeddings_after_title_change
        AFTER UPDATE OF window_title ON moments
        WHEN old.window_title IS NOT new.window_title
        BEGIN
            DELETE FROM moment_embeddings WHERE moment_rowid = old.rowid;
        END;

        CREATE TABLE embedding_vectors (
            id        INTEGER PRIMARY KEY,
            chunk_key BLOB NOT NULL UNIQUE,
            vector    BLOB NOT NULL
        );
        ALTER TABLE moment_embeddings
            ADD COLUMN vector_id INTEGER REFERENCES embedding_vectors(id);
        CREATE INDEX moment_embeddings_by_vector ON moment_embeddings(vector_id)
            WHERE vector_id IS NOT NULL;

        CREATE TRIGGER embedding_vectors_release AFTER DELETE ON moment_embeddings
        WHEN old.vector_id IS NOT NULL
            AND NOT EXISTS (SELECT 1 FROM moment_embeddings WHERE vector_id = old.vector_id)
        BEGIN
            DELETE FROM embedding_vectors WHERE id = old.vector_id;
        END;
        """
}
