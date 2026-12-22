import Foundation
import RecallCore

@testable import RecallStorage

enum OnceRuns {
    struct Ask {
        let name: String
        let query: String
        var app: String?
        var since: Date?
        var speech = false
    }

    static func screen(_ database: RecallDatabase, _ ask: Ask, limit: Int) throws -> [SearchHit] {
        guard let match = SearchQuery.ftsQuery(from: ask.query) else { return [] }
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
                WHERE moments_fts MATCH ?3
                  AND (?4 IS NULL OR m.app_name = ?4 COLLATE NOCASE OR m.bundle_id = ?4)
                  AND (?5 IS NULL OR m.timestamp >= ?5)
                  AND \(shown)
                ORDER BY moments_fts.rank
                """
            )
            try statement.bind(MomentStore.highlightStart, at: 1)
            try statement.bind(MomentStore.highlightEnd, at: 2)
            try statement.bind(match, at: 3)
            try statement.bind(ask.app, at: 4)
            try statement.bind(ask.since?.timeIntervalSince1970, at: 5)
            var rows: [(hit: SearchHit, score: Double, row: Int64)] = []
            while try statement.step() {
                let score = statement.double(at: 10)
                if rows.count >= limit, let last = rows.last, score != last.score { break }
                let moment = try MomentStore.moment(from: statement)
                rows.append((SearchHit(moment: moment, snippet: statement.string(at: 9) ?? ""), score, statement.int64(at: 11)))
            }
            rows.sort { left, right in
                if left.score != right.score { return left.score < right.score }
                let first = left.hit.moment.timestamp
                let second = right.hit.moment.timestamp
                return first != second ? first > second : left.row < right.row
            }
            return rows.prefix(limit).map { $0.hit }
        }
    }

    static func speech(_ database: RecallDatabase, _ ask: Ask, limit: Int) throws -> [String] {
        guard let match = SearchQuery.ftsQuery(from: ask.query) else { return [] }
        let raw = database.database
        return try raw.locked {
            let statement = try raw.prepare(
                """
                SELECT t.id, t.started_at, t.text, snippet(transcripts_fts, 0, ?1, ?2, '…', 12),
                       transcripts_fts.rank
                FROM transcripts_fts
                CROSS JOIN transcript_segments AS t ON t.id = transcripts_fts.rowid
                WHERE transcripts_fts MATCH ?3
                ORDER BY transcripts_fts.rank
                """
            )
            try statement.bind(MomentStore.highlightStart, at: 1)
            try statement.bind(MomentStore.highlightEnd, at: 2)
            try statement.bind(match, at: 3)
            var rows: [(line: String, start: Double, score: Double, id: Int64)] = []
            while try statement.step() {
                let score = statement.double(at: 4)
                if rows.count >= limit, let last = rows.last, score != last.score { break }
                let id = statement.int64(at: 0)
                let start = statement.double(at: 1)
                rows.append(("\(id)|\(statement.string(at: 2) ?? "")|\(statement.string(at: 3) ?? "")", start, score, id))
            }
            rows.sort { left, right in
                if left.score != right.score { return left.score < right.score }
                return left.start != right.start ? left.start > right.start : left.id < right.id
            }
            return rows.prefix(limit).map { $0.line }
        }
    }

    static func asks(_ database: RecallDatabase) throws -> [Ask] {
        let words = PerfText.words
        let week = try PerfHistory.newest(database).addingTimeInterval(-7 * 86_400)
        return [
            Ask(name: "start-1", query: String(words[0].prefix(1)) + "*"),
            Ask(name: "start-2", query: String(words[0].prefix(2)) + "*"),
            Ask(name: "start-3", query: String(words[900].prefix(3)) + "*"),
            Ask(name: "start-4", query: String(words[900].prefix(4)) + "*"),
            Ask(name: "start-rare", query: String(words[30_000].prefix(5)) + "*"),
            Ask(name: "word-and-start", query: words[3] + " " + String(words[900].prefix(3)) + "*"),
            Ask(name: "word-common", query: words[0]),
            Ask(name: "word-medium", query: words[900]),
            Ask(name: "word-rare", query: words[30_000]),
            Ask(name: "app-start-2", query: String(words[0].prefix(2)) + "*", app: "Safari"),
            Ask(name: "week-start-2", query: String(words[0].prefix(2)) + "*", since: week),
            Ask(name: "speech-start-2", query: String(words[0].prefix(2)) + "*", speech: true),
            Ask(name: "speech-common", query: words[0], speech: true),
        ]
    }

    static func now(_ database: RecallDatabase, _ ask: Ask, limit: Int) throws -> [String] {
        if ask.speech {
            return try database.transcripts.search(ask.query, limit: limit).map {
                "\($0.record.id ?? 0)|\($0.record.text)|\($0.snippet)"
            }
        }
        return try database.moments.search(ask.query, limit: limit, app: ask.app, since: ask.since)
            .map(line)
    }

    static func once(_ database: RecallDatabase, _ ask: Ask, limit: Int) throws -> [String] {
        if ask.speech { return try speech(database, ask, limit: limit) }
        return try screen(database, ask, limit: limit).map(line)
    }

    static func line(_ hit: SearchHit) -> String {
        "\(hit.moment.id)|\(hit.moment.timestamp.timeIntervalSince1970)|\(hit.moment.text)|\(hit.snippet)"
    }

    static func run(_ path: String, limit: Int) throws {
        let database = try PrefixRuns.open(URL(fileURLWithPath: path))
        for ask in try asks(database) {
            var times: [[Double]] = [[], [], []]
            var results: [[String]] = [[], [], []]
            var steady = true
            for round in 0..<6 {
                for turn in 0..<3 {
                    let which = (round + turn) % 3
                    let start = Date()
                    let found = try which == 1 ? once(database, ask, limit: limit) : now(database, ask, limit: limit)
                    let took = Date().timeIntervalSince(start) * 1_000
                    if round == 0 { results[which] = found } else { times[which].append(took) }
                    if found != results[which] { steady = false }
                }
            }
            let same = results[0] == results[1] && results[0] == results[2] && steady
            let place = zip(results[0], results[1]).enumerated().first { $0.element.0 != $0.element.1 }?.offset
            let shown = times.map { $0.map { f($0, 1) }.joined(separator: ",") }
            say(
                "once \(ask.name) rows \(limit) found \(results[0].count) \(same ? "SAME" : "DIFFER at \(place ?? -1)") "
                    + "main \(shown[0]) once \(shown[1]) main-again \(shown[2])"
            )
        }
    }
}
