import CryptoKit
import Foundation
import RecallCore

@testable import RecallStorage

enum PrefixRuns {
    static func onePass(_ database: RecallDatabase, _ query: String, limit: Int) throws -> ([SearchHit], Int) {
        guard let match = SearchQuery.ftsQuery(from: query) else { return ([], 0) }
        let raw = database.database
        return try raw.locked {
            let shown = try database.moments.shownSQL("m.")
            let statement = try raw.prepare(
                """
                SELECT m.id, m.timestamp, m.app_name, m.bundle_id, m.window_title,
                       m.url, moments_fts.text, m.source, m.updated_at,
                       snippet(moments_fts, -1, ?1, ?2, '…', 12), moments_fts.rank, m.rowid
                FROM moments_fts
                CROSS JOIN moments AS m ON m.rowid = moments_fts.rowid
                WHERE moments_fts MATCH ?3 AND \(shown)
                ORDER BY moments_fts.rank
                """
            )
            try statement.bind(MomentStore.highlightStart, at: 1)
            try statement.bind(MomentStore.highlightEnd, at: 2)
            try statement.bind(match, at: 3)
            var rows: [(hit: SearchHit, score: Double, row: Int64)] = []
            while try statement.step() {
                let score = statement.double(at: 10)
                if rows.count >= limit, let last = rows.last, score != last.score { break }
                rows.append(
                    (
                        SearchHit(
                            moment: try MomentStore.moment(from: statement),
                            snippet: statement.string(at: 9) ?? ""
                        ), score, statement.int64(at: 11)
                    )
                )
            }
            rows.sort {
                ($0.score, -$0.hit.moment.timestamp.timeIntervalSince1970, $0.row)
                    < ($1.score, -$1.hit.moment.timestamp.timeIntervalSince1970, $1.row)
            }
            return (rows.prefix(limit).map(\.hit), rows.count)
        }
    }

    static func digest(_ hits: [SearchHit]) -> String {
        let text = hits.map {
            "\($0.moment.id)|\($0.moment.timestamp.timeIntervalSince1970)|\($0.moment.windowTitle)|\($0.moment.text)|\($0.snippet)"
        }.joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    static func open(_ folder: URL) throws -> RecallDatabase {
        try RecallDatabase.open(in: folder, keyStore: PerfKeys())
    }

    static func plans(_ database: RecallDatabase) throws {
        for (name, sql) in [
            ("one_pass", "SELECT m.rowid FROM moments_fts CROSS JOIN moments AS m ON m.rowid = moments_fts.rowid WHERE moments_fts MATCH 'ka*' ORDER BY moments_fts.rank"),
            ("again", "WITH ranked AS MATERIALIZED (SELECT 1 AS hit, 1.0 AS score) SELECT m.id FROM moments_fts JOIN ranked ON ranked.hit = moments_fts.rowid JOIN moments AS m ON m.rowid = ranked.hit WHERE moments_fts MATCH 'ka*' ORDER BY ranked.score"),
        ] {
            let statement = try database.database.prepare("EXPLAIN QUERY PLAN " + sql)
            var parts: [String] = []
            while try statement.step() { parts.append(statement.string(at: 3) ?? "") }
            say("plan \(name): \(parts.joined(separator: " / "))")
        }
    }

    static func run(_ path: String, limit: Int) throws {
        let database = try open(URL(fileURLWithPath: path))
        try plans(database)
        let words = [0, 3, 40, 900, 5_000].map { PerfText.words[$0] }
        var queries: [String] = []
        for word in words {
            for length in [1, 2, 3, 4] where word.count >= length { queries.append(String(word.prefix(length)) + "*") }
        }
        queries += ["n1*", "n12*", "zzz*", "\(PerfText.words[0]) \(PerfText.words[900].prefix(3))*"]
        queries = queries.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        var same = 0
        var oldAll: [Double] = []
        var newAll: [Double] = []
        for query in queries {
            var old: [Double] = []
            var new: [Double] = []
            var marks: Set<String> = []
            var found = 0
            var stepped = 0
            for round in 0..<6 {
                for turn in 0..<2 {
                    let start = Date()
                    if (round + turn) % 2 == 0 {
                        let hits = try database.moments.search(query, limit: limit)
                        old.append(Date().timeIntervalSince(start) * 1_000)
                        marks.insert(digest(hits))
                        found = hits.count
                    } else {
                        let (hits, rows) = try onePass(database, query, limit: limit)
                        new.append(Date().timeIntervalSince(start) * 1_000)
                        marks.insert(digest(hits))
                        stepped = rows
                    }
                }
            }
            old.sort(); new.sort()
            if marks.count == 1 { same += 1 }
            oldAll.append(old[3]); newAll.append(new[3])
            say(
                "prefix \(query): hits \(found) rows_read \(stepped) now_ms \(f(old[3])) (\(f(old[0]))-\(f(old[5]))) "
                    + "once_ms \(f(new[3])) (\(f(new[0]))-\(f(new[5]))) results \(marks.count == 1 ? "same" : "DIFFERENT")"
            )
        }
        say(
            "prefix total: limit \(limit) queries \(queries.count) same \(same) now_ms \(f(oldAll.reduce(0, +))) "
                + "once_ms \(f(newAll.reduce(0, +))) footprint \(f(Usage.of().footprint)) peak \(f(Usage.of().lifetimePeak))"
        )
    }
}
