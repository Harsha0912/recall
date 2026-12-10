import Foundation
import RecallCore

extension EmbeddingStore {
    static let whitespaceCodes = [
        32, 9, 10, 11, 12, 13, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199,
        8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288,
    ].map(String.init).joined(separator: ", ")

    static func hasText(_ column: String) -> String {
        "trim(\(column), char(\(whitespaceCodes))) != ''"
    }

    public func pendingMoments(model: String, settledBefore: Date, limit: Int) throws
        -> [PendingMoment]
    {
        try database.locked {
            let unembedded = try database.prepare(
                """
                SELECT u.rowid FROM moments AS u
                WHERE NOT EXISTS (
                    SELECT 1 FROM moment_embeddings AS e
                    WHERE e.moment_rowid = u.rowid AND e.model IN (?1, ?2))
                ORDER BY u.timestamp DESC
                """
            )
            try unembedded.bind(model, at: 1)
            try unembedded.bind(Self.failureModel(for: model), at: 2)
            let settled = try database.prepare(
                """
                SELECT m.id, m.timestamp, m.app_name, m.bundle_id, m.window_title,
                       m.url, m.text, m.source, m.updated_at, m.rowid
                FROM moments AS m
                WHERE m.rowid = ?1 AND coalesce(m.updated_at, m.timestamp) < ?2
                """
            )
            try settled.bind(settledBefore, at: 2)
            var pending: [PendingMoment] = []
            while pending.count < limit, try unembedded.step() {
                try settled.reset()
                try settled.bind(unembedded.int64(at: 0), at: 1)
                guard try settled.step() else { continue }
                let moment = try MomentStore.moment(from: settled)
                pending.append(PendingMoment(rowID: settled.int64(at: 9), moment: moment))
            }
            return pending
        }
    }

    public func pendingTranscripts(model: String, settledBefore: Date, limit: Int) throws
        -> [PendingTranscript]
    {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT \(TranscriptStore.columns) FROM transcript_segments AS t
                WHERE t.ended_at < ?2 AND \(Self.hasText("t.text"))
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

    public func counts(model: String) throws -> EmbeddingCounts {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT
                  (SELECT count(DISTINCT moment_rowid) FROM moment_embeddings WHERE model = ?1),
                  (SELECT count(*) FROM moments),
                  (SELECT count(DISTINCT transcript_id) FROM transcript_embeddings
                   WHERE model = ?1),
                  (SELECT count(*) FROM transcript_segments WHERE \(Self.hasText("text"))),
                  (SELECT count(*) FROM moment_embeddings WHERE model = ?2),
                  (SELECT count(*) FROM transcript_embeddings AS e
                   JOIN transcript_segments AS t ON t.id = e.transcript_id
                   WHERE e.model = ?2 AND \(Self.hasText("t.text")))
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
