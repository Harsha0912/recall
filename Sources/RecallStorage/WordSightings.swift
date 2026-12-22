import Foundation

extension RecallDatabase {
    package func sightings(of queries: [String], upTo limit: Int) throws -> [Int] {
        let screens = try moments.sightings(of: queries, upTo: limit)
        let speech = try transcripts.sightings(of: queries, upTo: limit)
        return zip(screens, speech).map { $0 + $1 }
    }
}

extension MomentStore {
    fileprivate func sightings(of queries: [String], upTo limit: Int) throws -> [Int] {
        try database.sightings(
            of: queries,
            upTo: limit,
            matching: """
                SELECT 1 FROM moments_fts
                JOIN moments AS m ON m.rowid = moments_fts.rowid
                WHERE moments_fts MATCH ?1
                  AND \(Self.originalSQL("m."))
                  AND \(try shownSQL("m."))
                """
        )
    }
}

extension TranscriptStore {
    fileprivate func sightings(of queries: [String], upTo limit: Int) throws -> [Int] {
        try database.sightings(
            of: queries,
            upTo: limit,
            matching: "SELECT 1 FROM transcripts_fts WHERE transcripts_fts MATCH ?1"
        )
    }
}

extension Database {
    private static let sightingsPerTurn = 100

    fileprivate func sightings(
        of queries: [String],
        upTo limit: Int,
        matching sql: String
    ) throws -> [Int] {
        var counts: [Int] = []
        for start in stride(from: 0, to: queries.count, by: Self.sightingsPerTurn) {
            let turn = queries[start..<min(start + Self.sightingsPerTurn, queries.count)]
            counts += try whileWanted {
                let statement = try prepare("SELECT count(*) FROM (\(sql) LIMIT ?2)")
                return try turn.map { query in
                    guard let ftsQuery = SearchQuery.ftsQuery(from: query) else { return 0 }
                    try statement.reset()
                    try statement.bind(ftsQuery, at: 1)
                    try statement.bind(limit, at: 2)
                    return try statement.step() ? statement.int(at: 0) : 0
                }
            }
        }
        return counts
    }
}
