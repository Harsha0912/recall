import Foundation

extension RecallDatabase {
    static let tableQueries = [
        """
        SELECT 'bytes ' || name, sum(pgsize), NULL FROM dbstat
        WHERE name NOT LIKE '%meeting_notes%' GROUP BY name ORDER BY 2 DESC
        """,
        "SELECT 'moments, updated', count(*), sum(updated_at IS NOT NULL) FROM moments",
        "SELECT 'text blocks, characters', count(*), sum(length(text)) FROM text_blocks",
        "SELECT 'moment blocks', count(*), NULL FROM moment_blocks",
        """
        SELECT 'screen vectors, links', count(*),
            (SELECT count(*) FROM moment_embeddings WHERE vector_id IS NOT NULL)
        FROM embedding_vectors
        """,
        """
        SELECT 'last 24 hours ' || app_name, count(*), NULL FROM moments
        WHERE timestamp >= CAST(strftime('%s', 'now') AS REAL) - 86400
        GROUP BY app_name ORDER BY 2 DESC LIMIT 10
        """,
        """
        SELECT 'rows moments_fts_docsize', count(*), NULL FROM moments_fts_docsize
        UNION ALL SELECT 'rows moments_fts_idx', count(*), NULL FROM moments_fts_idx
        UNION ALL SELECT 'term bytes moments_fts_idx', coalesce(sum(length(term)), 0), NULL
            FROM moments_fts_idx
        UNION ALL SELECT 'segments moments_fts_idx', count(DISTINCT segid), NULL FROM moments_fts_idx
        UNION ALL SELECT 'rows moments_fts_data', count(*), NULL FROM moments_fts_data
        UNION ALL SELECT 'rows transcripts_fts_docsize', count(*), NULL FROM transcripts_fts_docsize
        UNION ALL SELECT 'rows transcripts_fts_idx', count(*), NULL FROM transcripts_fts_idx
        UNION ALL SELECT 'term bytes transcripts_fts_idx', coalesce(sum(length(term)), 0), NULL
            FROM transcripts_fts_idx
        UNION ALL SELECT 'segments transcripts_fts_idx', count(DISTINCT segid), NULL
            FROM transcripts_fts_idx
        UNION ALL SELECT 'rows transcripts_fts_data', count(*), NULL FROM transcripts_fts_data
        UNION ALL SELECT 'rows moment_embeddings', count(*), NULL FROM moment_embeddings
        UNION ALL SELECT 'rows transcript_embeddings', count(*), NULL FROM transcript_embeddings
        """,
    ]

    public func tableLines() throws -> [String] {
        try database.locked {
            var lines: [String] = []
            for sql in Self.tableQueries {
                let statement = try database.prepare(sql)
                while try statement.step() {
                    let values = (0..<3).compactMap { statement.string(at: $0) }
                    lines.append(values.joined(separator: "  "))
                }
            }
            return lines
        }
    }
}
