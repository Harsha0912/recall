import Foundation

package struct BestAndNewest<Hit: Sendable>: Sendable {
    package var best: [Hit]
    package var newest: [Hit]

    package init(best: [Hit] = [], newest: [Hit] = []) {
        self.best = best
        self.newest = newest
    }
}

private let newestScanned = 120
private let fewestPerWindow = 3

extension MomentStore {
    package func bestAndNewest(
        _ query: String,
        best: Int,
        newest: Int,
        app: String? = nil,
        since: Date? = nil,
        until: Date? = nil,
        mentioning words: [String] = [],
        phrase: Bool = false
    ) throws -> BestAndNewest<SearchHit> {
        guard let ftsQuery = SearchQuery.ftsQuery(from: query, phrase: phrase) else {
            return BestAndNewest()
        }
        return try database.whileWanted {
            let statement = try database.prepare(
                """
                WITH matched AS MATERIALIZED (
                    SELECT m.rowid AS hit, bm25(moments_fts) AS score, m.timestamp AS time
                    FROM moments_fts
                    JOIN moments AS m ON m.rowid = moments_fts.rowid
                    WHERE moments_fts MATCH ?3
                      AND (?4 IS NULL OR m.app_name = ?4 COLLATE NOCASE OR m.bundle_id = ?4)
                      AND (?5 IS NULL OR m.timestamp >= ?5)
                      AND (?6 IS NULL OR m.timestamp < ?6)
                      AND \(MentionFilter.sql(firstParameter: 8, table: "m."))
                      AND (?4 IS NOT NULL OR \(Self.originalSQL("m.")))
                      AND \(try shownSQL("m."))
                ),
                best AS MATERIALIZED (
                    SELECT hit, score FROM matched ORDER BY score, time DESC, hit LIMIT ?7
                ),
                newest AS MATERIALIZED (
                    SELECT hit FROM matched ORDER BY hit DESC
                    LIMIT \(max(newest * 3, newestScanned))
                ),
                spread AS MATERIALIZED (
                    SELECT newest.hit,
                           row_number() OVER (
                               PARTITION BY m.app_name, m.window_title ORDER BY newest.hit DESC
                           ) AS place
                    FROM newest JOIN moments AS m ON m.rowid = newest.hit
                ),
                picked AS MATERIALIZED (
                    SELECT hit FROM best
                    UNION
                    SELECT hit FROM (
                        SELECT hit FROM spread
                        WHERE place <= \(max(newest / 8, fewestPerWindow))
                        ORDER BY hit DESC
                        LIMIT \(newest)
                    )
                )
                SELECT m.id, m.timestamp, m.app_name, m.bundle_id, m.window_title,
                       m.url, moments_fts.text, m.source, m.updated_at,
                       snippet(moments_fts, -1, ?1, ?2, '…', 12), best.hit IS NULL
                FROM moments_fts
                CROSS JOIN picked ON picked.hit = moments_fts.rowid
                CROSS JOIN moments AS m ON m.rowid = picked.hit
                LEFT JOIN best ON best.hit = picked.hit
                WHERE moments_fts MATCH ?3
                ORDER BY best.hit IS NULL, best.score, m.timestamp DESC, m.rowid
                """
            )
            try statement.bind(phrase ? "" : Self.highlightStart, at: 1)
            try statement.bind(phrase ? "" : Self.highlightEnd, at: 2)
            try statement.bind(ftsQuery, at: 3)
            try statement.bind(app, at: 4)
            try statement.bind(since?.timeIntervalSince1970, at: 5)
            try statement.bind(until?.timeIntervalSince1970, at: 6)
            try statement.bind(best, at: 7)
            try MentionFilter.bind(words, to: statement, from: 8)

            var found = BestAndNewest<SearchHit>()
            while try statement.step() {
                let hit = SearchHit(
                    moment: try Self.moment(from: statement),
                    snippet: statement.string(at: 9) ?? ""
                )
                if statement.int(at: 10) == 0 {
                    found.best.append(hit)
                } else {
                    found.newest.append(hit)
                }
            }
            return found
        }
    }
}

extension TranscriptStore {
    package func bestAndNewest(
        _ query: String,
        best: Int,
        newest: Int,
        since: Date? = nil,
        until: Date? = nil,
        speaker: String? = nil,
        phrase: Bool = false
    ) throws -> BestAndNewest<TranscriptHit> {
        guard let ftsQuery = SearchQuery.ftsQuery(from: query, phrase: phrase) else {
            return BestAndNewest()
        }
        return try database.whileWanted {
            let statement = try database.prepare(
                """
                WITH matched AS MATERIALIZED (
                    SELECT t.id AS hit, bm25(transcripts_fts) AS score, t.started_at AS time
                    FROM transcripts_fts
                    JOIN transcript_segments AS t ON t.id = transcripts_fts.rowid
                    WHERE transcripts_fts MATCH ?3
                      AND (?4 IS NULL OR t.started_at >= ?4)
                      AND (?5 IS NULL OR t.started_at < ?5)
                      AND (?6 IS NULL OR t.speaker = ?6 COLLATE NOCASE)
                ),
                best AS MATERIALIZED (
                    SELECT hit, score FROM matched ORDER BY score, time DESC, hit LIMIT ?7
                ),
                picked AS MATERIALIZED (
                    SELECT hit FROM best
                    UNION
                    SELECT hit FROM (
                        SELECT hit FROM matched ORDER BY hit DESC LIMIT \(newest)
                    )
                )
                SELECT t.id, t.audio_segment_id, t.stream, t.started_at, t.ended_at,
                       t.speaker, t.text,
                       snippet(transcripts_fts, 0, ?1, ?2, '…', 12), best.hit IS NULL
                FROM transcripts_fts
                CROSS JOIN picked ON picked.hit = transcripts_fts.rowid
                CROSS JOIN transcript_segments AS t ON t.id = picked.hit
                LEFT JOIN best ON best.hit = picked.hit
                WHERE transcripts_fts MATCH ?3
                ORDER BY best.hit IS NULL, best.score, t.started_at DESC, t.id
                """
            )
            try statement.bind(phrase ? "" : MomentStore.highlightStart, at: 1)
            try statement.bind(phrase ? "" : MomentStore.highlightEnd, at: 2)
            try statement.bind(ftsQuery, at: 3)
            try statement.bind(since, at: 4)
            try statement.bind(until, at: 5)
            try statement.bind(speaker, at: 6)
            try statement.bind(best, at: 7)

            var found = BestAndNewest<TranscriptHit>()
            while try statement.step() {
                let hit = TranscriptHit(
                    record: try Self.record(from: statement),
                    snippet: statement.string(at: 7) ?? ""
                )
                if statement.int(at: 8) == 0 {
                    found.best.append(hit)
                } else {
                    found.newest.append(hit)
                }
            }
            return found
        }
    }
}
