import Foundation
import RecallCore

public final class MomentStore: @unchecked Sendable {
    public static let highlightStart = "**"
    public static let highlightEnd = "**"

    let database: Database
    let hidden: ShareFilter

    init(database: Database, hidden: ShareFilter = ShareFilter()) {
        self.database = database
        self.hidden = hidden
    }

    public convenience init(databaseURL: URL, keyStore: KeyStore) throws {
        self.init(
            database: try RecallDatabase.connect(databaseURL: databaseURL, keyStore: keyStore)
        )
    }

    public func insert(_ moment: Moment) throws {
        try database.inWriteScope {
            let statement = try database.prepare(
                """
                INSERT INTO moments
                    (id, timestamp, app_name, bundle_id, window_title, url, text, source, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, '', ?, ?)
                """
            )
            try statement.bind(moment.id.uuidString, at: 1)
            try statement.bind(moment.timestamp.timeIntervalSince1970, at: 2)
            try statement.bind(moment.appName, at: 3)
            try statement.bind(moment.bundleID, at: 4)
            try statement.bind(moment.windowTitle, at: 5)
            try statement.bind(moment.url, at: 6)
            try statement.bind(moment.source.rawValue, at: 7)
            try statement.bind(moment.updatedAt?.timeIntervalSince1970, at: 8)
            _ = try statement.step()
            database.momentSpan.note(moment)
            let rowID = database.lastInsertRowID
            try writeBlocks(of: moment.text, rowID: rowID)
            try index(rowID: rowID, moment: moment, command: nil)
        }
    }

    public func update(_ moment: Moment) throws {
        _ = try update(moment, replacing: nil)
    }

    package func update(_ moment: Moment, replacing expected: Moment?) throws -> Bool {
        try database.inWriteScope {
            guard let old = try storedRow(id: moment.id) else { return false }
            if var expected {
                expected.timestamp = Date(
                    timeIntervalSince1970: expected.timestamp.timeIntervalSince1970
                )
                expected.updatedAt = expected.updatedAt.map {
                    Date(timeIntervalSince1970: $0.timeIntervalSince1970)
                }
                guard old.moment == expected else { return false }
            }
            let textChanged = old.moment.text != moment.text
            let reindex =
                textChanged || old.moment.windowTitle != moment.windowTitle
                || old.moment.url != moment.url
            if reindex {
                try index(rowID: old.rowID, moment: old.moment, command: "delete")
            }
            if textChanged {
                try rewriteBlocks(of: moment.text, rowID: old.rowID)
            }
            let statement = try database.prepare(
                """
                UPDATE moments SET window_title = ?, url = ?, updated_at = ?,
                    text = iif(?5, '', text)
                WHERE rowid = ?4
                """
            )
            try statement.bind(moment.windowTitle, at: 1)
            try statement.bind(moment.url, at: 2)
            try statement.bind(moment.updatedAt?.timeIntervalSince1970, at: 3)
            try statement.bind(old.rowID, at: 4)
            try statement.bind(textChanged ? 1 : 0, at: 5)
            _ = try statement.step()
            var stored = moment
            stored.timestamp = old.moment.timestamp
            database.momentSpan.note(stored)
            if reindex {
                var indexed = moment
                indexed.appName = old.moment.appName
                try index(rowID: old.rowID, moment: indexed, command: nil)
            }
            if textChanged {
                try forgetVectors(rowID: old.rowID)
            }
            return true
        }
    }

    public func search(
        _ query: String,
        limit: Int = 20,
        app: String? = nil,
        since: Date? = nil,
        until: Date? = nil,
        mentioning words: [String] = []
    ) throws -> [SearchHit] {
        try search(
            query,
            limit: limit,
            app: app,
            since: since,
            until: until,
            mentioning: words,
            phrase: false
        )
    }

    package func search(
        _ query: String,
        limit: Int = 20,
        app: String? = nil,
        since: Date? = nil,
        until: Date? = nil,
        mentioning words: [String] = [],
        phrase: Bool,
        snippets: Bool = true
    ) throws -> [SearchHit] {
        guard let ftsQuery = SearchQuery.ftsQuery(from: query, phrase: phrase) else { return [] }
        return try database.locked {
            try search(
                ftsQuery: ftsQuery,
                phrase: phrase,
                limit: limit,
                app: app,
                since: since,
                until: until,
                words: words,
                snippets: snippets
            )
        }
    }

    private func search(
        ftsQuery: String,
        phrase: Bool,
        limit: Int,
        app: String?,
        since: Date?,
        until: Date?,
        words: [String],
        snippets: Bool
    ) throws -> [SearchHit] {
        let shown = try shownSQL("m.")
        let excerpt = snippets ? "snippet(moments_fts, -1, ?1, ?2, '…', 12)" : "''"
        let matches = """
            FROM moments_fts
            JOIN moments AS m ON m.rowid = moments_fts.rowid
            WHERE moments_fts MATCH ?3
              AND (?4 IS NULL OR m.app_name = ?4 COLLATE NOCASE OR m.bundle_id = ?4)
              AND (?5 IS NULL OR m.timestamp >= ?5)
              AND (?6 IS NULL OR m.timestamp < ?6)
              AND \(MentionFilter.sql(firstParameter: 8, table: "m."))
              AND \(shown)
            """
        let sql: String
        if ftsQuery.hasSuffix("*"), app == nil, since == nil, until == nil, words.isEmpty {
            let typed = try typedMatches(
                ftsQuery: ftsQuery,
                phrase: phrase,
                limit: limit,
                excerpt: excerpt,
                shown: shown
            )
            if let typed { return typed }
            sql = """
                WITH ranked AS MATERIALIZED (
                    SELECT m.rowid AS hit, bm25(moments_fts) AS score
                    \(matches)
                    ORDER BY score, m.timestamp DESC, m.rowid
                    LIMIT ?7
                )
                SELECT m.id, m.timestamp, m.app_name, m.bundle_id, m.window_title,
                       m.url, moments_fts.text, m.source, m.updated_at,
                       \(excerpt)
                FROM moments_fts
                JOIN ranked ON ranked.hit = moments_fts.rowid
                JOIN moments AS m ON m.rowid = ranked.hit
                WHERE moments_fts MATCH ?3
                ORDER BY ranked.score, m.timestamp DESC, m.rowid
                """
        } else {
            sql = """
                SELECT m.id, m.timestamp, m.app_name, m.bundle_id, m.window_title,
                       m.url, \(Self.text), m.source, m.updated_at,
                       \(excerpt)
                \(matches)
                ORDER BY bm25(moments_fts), m.timestamp DESC
                LIMIT ?7
                """
        }
        let statement = try database.prepare(sql)
        try statement.bind(phrase ? "" : Self.highlightStart, at: 1)
        try statement.bind(phrase ? "" : Self.highlightEnd, at: 2)
        try statement.bind(ftsQuery, at: 3)
        try statement.bind(app, at: 4)
        try statement.bind(since?.timeIntervalSince1970, at: 5)
        try statement.bind(until?.timeIntervalSince1970, at: 6)
        try statement.bind(limit, at: 7)
        try MentionFilter.bind(words, to: statement, from: 8)

        var hits: [SearchHit] = []
        while try statement.step() {
            let moment = try Self.moment(from: statement)
            hits.append(SearchHit(moment: moment, snippet: statement.string(at: 9) ?? ""))
        }
        return hits
    }

    static let mostTiesRead = 200

    private func typedMatches(
        ftsQuery: String,
        phrase: Bool,
        limit: Int,
        excerpt: String,
        shown: String
    ) throws -> [SearchHit]? {
        guard limit > 0 else { return nil }
        let statement = try database.prepare(
            """
            SELECT m.id, m.timestamp, m.app_name, m.bundle_id, m.window_title,
                   m.url, moments_fts.text, m.source, m.updated_at,
                   \(excerpt), moments_fts.rank, m.rowid
            FROM moments_fts
            CROSS JOIN moments AS m ON m.rowid = moments_fts.rowid
            WHERE moments_fts MATCH ?3
              AND \(shown)
            ORDER BY moments_fts.rank
            """
        )
        try statement.bind(phrase ? "" : Self.highlightStart, at: 1)
        try statement.bind(phrase ? "" : Self.highlightEnd, at: 2)
        try statement.bind(ftsQuery, at: 3)

        var rows: [(hit: SearchHit, score: Double, time: Double, rowID: Int64)] = []
        while try statement.step() {
            let score = statement.double(at: 10)
            if rows.count >= limit {
                if score != rows[limit - 1].score { break }
                guard rows.count - limit < Self.mostTiesRead else { return nil }
            }
            let hit = SearchHit(
                moment: try Self.moment(from: statement),
                snippet: statement.string(at: 9) ?? ""
            )
            rows.append((hit, score, statement.double(at: 1), statement.int64(at: 11)))
        }
        rows.sort { first, second in
            if first.score != second.score { return first.score < second.score }
            if first.time != second.time { return first.time > second.time }
            return first.rowID < second.rowID
        }
        return rows.prefix(limit).map(\.hit)
    }

    public func count() throws -> Int {
        try database.locked {
            let clause = hidden.isEmpty ? "" : " WHERE \(try shownSQL(""))"
            let statement = try database.prepare("SELECT count(*) FROM moments\(clause)")
            return try statement.step() ? statement.int(at: 0) : 0
        }
    }

    static let text = Schema.momentText("m")

    static let columns = """
        m.id, m.timestamp, m.app_name, m.bundle_id, m.window_title,
        m.url, \(text), m.source, m.updated_at
        """

    static let columnsWithoutText = """
        m.id, m.timestamp, m.app_name, m.bundle_id, m.window_title,
        m.url, '', m.source, m.updated_at
        """

    static func moment(from row: Statement) throws -> Moment {
        guard
            let idText = row.string(at: 0),
            let id = UUID(uuidString: idText),
            let sourceText = row.string(at: 7),
            let source = Moment.Source(rawValue: sourceText)
        else {
            throw StorageError.corruptRow(row.string(at: 0) ?? "missing id")
        }
        return Moment(
            id: id,
            timestamp: Date(timeIntervalSince1970: row.double(at: 1)),
            appName: row.string(at: 2) ?? "",
            bundleID: row.string(at: 3) ?? "",
            windowTitle: row.string(at: 4) ?? "",
            url: row.string(at: 5),
            text: row.string(at: 6) ?? "",
            source: source,
            updatedAt: row.isNull(at: 8) ? nil : Date(timeIntervalSince1970: row.double(at: 8))
        )
    }
}
