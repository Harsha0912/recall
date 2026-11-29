extension Schema {
    /// Schema version 3: the tables for audio, transcripts and the visual record.
    ///
    /// Times are seconds since 1970 (REAL), like `moments.timestamp`. File
    /// paths are relative to the data folder, so moving the folder keeps
    /// them valid. Every table has an index on its time columns, because
    /// almost every query asks "what happened between these two times?".
    static let mediaTables = """
        -- One encrypted audio file per row. stream is 'mic' or 'system'.
        CREATE TABLE audio_segments (
            id         INTEGER PRIMARY KEY,
            stream     TEXT NOT NULL CHECK (stream IN ('mic', 'system')),
            file       TEXT NOT NULL,
            started_at REAL NOT NULL,
            ended_at   REAL NOT NULL,
            bytes      INTEGER NOT NULL
        );
        CREATE INDEX audio_segments_by_time ON audio_segments(started_at, ended_at);

        -- What was said. The text stays when its audio file is deleted, so
        -- audio_segment_id becomes NULL instead of removing the row.
        CREATE TABLE transcript_segments (
            id               INTEGER PRIMARY KEY,
            audio_segment_id INTEGER REFERENCES audio_segments(id) ON DELETE SET NULL,
            stream           TEXT NOT NULL CHECK (stream IN ('mic', 'system')),
            started_at       REAL NOT NULL,
            ended_at         REAL NOT NULL,
            speaker          TEXT,
            text             TEXT NOT NULL
        );
        CREATE INDEX transcript_segments_by_time
            ON transcript_segments(started_at, ended_at);
        CREATE INDEX transcript_segments_by_audio ON transcript_segments(audio_segment_id);

        -- Same idea as moments_fts: an external-content index kept in sync
        -- by triggers, so no Swift code can forget to update it.
        CREATE VIRTUAL TABLE transcripts_fts USING fts5(
            text, speaker,
            content = 'transcript_segments',
            content_rowid = 'id',
            tokenize = 'unicode61 remove_diacritics 2'
        );

        CREATE TRIGGER transcripts_after_insert AFTER INSERT ON transcript_segments BEGIN
            INSERT INTO transcripts_fts(rowid, text, speaker)
            VALUES (new.id, new.text, new.speaker);
        END;

        CREATE TRIGGER transcripts_after_delete AFTER DELETE ON transcript_segments BEGIN
            INSERT INTO transcripts_fts(transcripts_fts, rowid, text, speaker)
            VALUES ('delete', old.id, old.text, old.speaker);
        END;

        CREATE TRIGGER transcripts_after_update AFTER UPDATE ON transcript_segments BEGIN
            INSERT INTO transcripts_fts(transcripts_fts, rowid, text, speaker)
            VALUES ('delete', old.id, old.text, old.speaker);
            INSERT INTO transcripts_fts(rowid, text, speaker)
            VALUES (new.id, new.text, new.speaker);
        END;

        -- One encrypted video file (about 5 minutes of one display) per row.
        CREATE TABLE video_segments (
            id         INTEGER PRIMARY KEY,
            display_id INTEGER NOT NULL,
            file       TEXT NOT NULL,
            started_at REAL NOT NULL,
            ended_at   REAL NOT NULL,
            bytes      INTEGER NOT NULL,
            width      INTEGER NOT NULL,
            height     INTEGER NOT NULL
        );
        CREATE INDEX video_segments_by_time ON video_segments(started_at, ended_at);

        -- One kept frame: where it sits in its video segment, and the text
        -- moment captured at the same time. Deleting a segment deletes its
        -- frames. Deleting a moment only clears the link.
        CREATE TABLE frames (
            id               INTEGER PRIMARY KEY,
            captured_at      REAL NOT NULL,
            display_id       INTEGER NOT NULL,
            video_segment_id INTEGER NOT NULL
                REFERENCES video_segments(id) ON DELETE CASCADE,
            offset_ms        INTEGER NOT NULL,
            moment_rowid     INTEGER REFERENCES moments(rowid) ON DELETE SET NULL
        );
        CREATE INDEX frames_by_time ON frames(captured_at);
        CREATE INDEX frames_by_segment ON frames(video_segment_id);
        CREATE INDEX frames_by_moment ON frames(moment_rowid);
        """
}
