import Foundation
import RecallCore

extension EmbeddingStore {
    /// Moments with no vectors from `model`, newest first, so the most
    /// recent history becomes searchable first.
    ///
    /// Only moments last changed before `settledBefore` count. A chat reply
    /// that is still streaming in updates its moment every few seconds, and
    /// embedding each version would waste work on text that is about to
    /// change again.
    public func pendingMoments(model: String, settledBefore: Date, limit: Int) throws
        -> [PendingMoment]
    {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT m.id, m.timestamp, m.app_name, m.bundle_id, m.window_title,
                       m.url, m.text, m.source, m.updated_at, m.rowid
                FROM moments AS m
                WHERE coalesce(m.updated_at, m.timestamp) < ?2
                  AND NOT EXISTS (
                      SELECT 1 FROM moment_embeddings AS e
                      WHERE e.moment_rowid = m.rowid AND e.model IN (?1, ?4))
                ORDER BY m.timestamp DESC
                LIMIT ?3
                """
            )
            try statement.bind(model, at: 1)
            try statement.bind(settledBefore, at: 2)
            try statement.bind(limit, at: 3)
            try statement.bind(Self.failureModel(for: model), at: 4)
            var pending: [PendingMoment] = []
            while try statement.step() {
                let moment = try MomentStore.moment(from: statement)
                pending.append(PendingMoment(rowID: statement.int64(at: 9), moment: moment))
            }
            return pending
        }
    }

    /// Transcript segments with no vectors from `model`, newest first.
    /// Segments with no words are skipped: they have nothing to find.
    public func pendingTranscripts(model: String, settledBefore: Date, limit: Int) throws
        -> [PendingTranscript]
    {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT \(TranscriptStore.columns) FROM transcript_segments AS t
                WHERE t.ended_at < ?2 AND trim(t.text) != ''
                  AND NOT EXISTS (
                      SELECT 1 FROM transcript_embeddings AS e
                      WHERE e.transcript_id = t.id AND e.model IN (?1, ?4))
                ORDER BY t.started_at DESC
                LIMIT ?3
                """
            )
            try statement.bind(model, at: 1)
            try statement.bind(settledBefore, at: 2)
            try statement.bind(limit, at: 3)
            try statement.bind(Self.failureModel(for: model), at: 4)
            var pending: [PendingTranscript] = []
            while try statement.step() {
                pending.append(
                    PendingTranscript(record: try TranscriptStore.record(from: statement))
                )
            }
            return pending
        }
    }

    /// How many rows have vectors from `model` and how many still wait.
    /// Rows that have not settled yet count as waiting.
    public func counts(model: String) throws -> EmbeddingCounts {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT
                  (SELECT count(DISTINCT moment_rowid) FROM moment_embeddings WHERE model = ?1),
                  (SELECT count(*) FROM moments),
                  (SELECT count(DISTINCT transcript_id) FROM transcript_embeddings
                   WHERE model = ?1),
                  (SELECT count(*) FROM transcript_segments WHERE trim(text) != ''),
                  (SELECT count(*) FROM moment_embeddings WHERE model = ?2),
                  (SELECT count(*) FROM transcript_embeddings AS e
                   JOIN transcript_segments AS t ON t.id = e.transcript_id
                   WHERE e.model = ?2 AND trim(t.text) != '')
                """
            )
            try statement.bind(model, at: 1)
            try statement.bind(Self.failureModel(for: model), at: 2)
            var counts = EmbeddingCounts()
            if try statement.step() {
                counts.indexedMoments = statement.int(at: 0)
                counts.failedMoments = statement.int(at: 4)
                counts.pendingMoments =
                    statement.int(at: 1) - counts.indexedMoments - counts.failedMoments
                counts.indexedTranscripts = statement.int(at: 2)
                counts.failedTranscripts = statement.int(at: 5)
                counts.pendingTranscripts =
                    statement.int(at: 3) - counts.indexedTranscripts - counts.failedTranscripts
            }
            return counts
        }
    }
}
