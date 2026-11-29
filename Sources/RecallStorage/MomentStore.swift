import Foundation
import RecallCore

/// Saves moments in an encrypted database and finds them again with full-text search.
///
/// Get one from `RecallDatabase.moments`, which shares one connection with
/// the other stores. It is safe to call from any thread, but keeping all
/// screen text writes in one place keeps their order easy to reason about.
public final class MomentStore: @unchecked Sendable {
    /// Marks around matching words in `SearchHit.snippet`.
    public static let highlightStart = "**"
    public static let highlightEnd = "**"

    let database: Database

    init(database: Database) {
        self.database = database
    }

    /// Opens the database at `databaseURL` with its own connection.
    ///
    /// Kept so code from milestone 1 still works. New code should open a
    /// `RecallDatabase` and use its `moments`. The key rules are the same:
    /// see `RecallDatabase.init(databaseURL:keyStore:)`.
    public convenience init(databaseURL: URL, keyStore: KeyStore) throws {
        self.init(
            database: try RecallDatabase.connect(databaseURL: databaseURL, keyStore: keyStore)
        )
    }

    /// Saves one moment. The text should already be redacted.
    public func insert(_ moment: Moment) throws {
        try database.locked {
            let statement = try database.prepare(
                """
                INSERT INTO moments
                    (id, timestamp, app_name, bundle_id, window_title, url, text, source, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """
            )
            try statement.bind(moment.id.uuidString, at: 1)
            try statement.bind(moment.timestamp.timeIntervalSince1970, at: 2)
            try statement.bind(moment.appName, at: 3)
            try statement.bind(moment.bundleID, at: 4)
            try statement.bind(moment.windowTitle, at: 5)
            try statement.bind(moment.url, at: 6)
            try statement.bind(moment.text, at: 7)
            try statement.bind(moment.source.rawValue, at: 8)
            try statement.bind(moment.updatedAt?.timeIntervalSince1970, at: 9)
            _ = try statement.step()
        }
    }

    /// Replaces the text, title, URL and `updatedAt` of a saved moment, found
    /// by its `id`. The start time stays. The text should already be redacted.
    public func update(_ moment: Moment) throws {
        try database.locked {
            let statement = try database.prepare(
                """
                UPDATE moments SET window_title = ?, url = ?, text = ?, updated_at = ?
                WHERE id = ?
                """
            )
            try statement.bind(moment.windowTitle, at: 1)
            try statement.bind(moment.url, at: 2)
            try statement.bind(moment.text, at: 3)
            try statement.bind(moment.updatedAt?.timeIntervalSince1970, at: 4)
            try statement.bind(moment.id.uuidString, at: 5)
            _ = try statement.step()
        }
    }

    /// Finds moments whose text, window title, app name or URL contain every
    /// word in `query`. Best matches come first; equal matches show the newest first.
    ///
    /// - Parameters:
    ///   - app: Only moments from this app, by name or bundle ID.
    ///   - since: Only moments at or after this time.
    ///   - until: Only moments before this time.
    public func search(
        _ query: String,
        limit: Int = 20,
        app: String? = nil,
        since: Date? = nil,
        until: Date? = nil
    ) throws -> [SearchHit] {
        guard let ftsQuery = SearchQuery.ftsQuery(from: query) else { return [] }
        return try database.locked {
            try search(ftsQuery: ftsQuery, limit: limit, app: app, since: since, until: until)
        }
    }

    private func search(
        ftsQuery: String,
        limit: Int,
        app: String?,
        since: Date?,
        until: Date?
    ) throws -> [SearchHit] {
        // snippet(table, -1, ...) lets FTS5 pick the column that matched best.
        // bm25() is lower for better matches, so we sort ascending.
        // ?1 to ?7 are numbered so each bind below names the value it fills.
        let statement = try database.prepare(
            """
            SELECT m.id, m.timestamp, m.app_name, m.bundle_id, m.window_title,
                   m.url, m.text, m.source, m.updated_at,
                   snippet(moments_fts, -1, ?1, ?2, '…', 12)
            FROM moments_fts
            JOIN moments AS m ON m.rowid = moments_fts.rowid
            WHERE moments_fts MATCH ?3
              AND (?4 IS NULL OR m.app_name = ?4 COLLATE NOCASE OR m.bundle_id = ?4)
              AND (?5 IS NULL OR m.timestamp >= ?5)
              AND (?6 IS NULL OR m.timestamp < ?6)
            ORDER BY bm25(moments_fts), m.timestamp DESC
            LIMIT ?7
            """
        )
        try statement.bind(Self.highlightStart, at: 1)
        try statement.bind(Self.highlightEnd, at: 2)
        try statement.bind(ftsQuery, at: 3)
        try statement.bind(app, at: 4)
        try statement.bind(since?.timeIntervalSince1970, at: 5)
        try statement.bind(until?.timeIntervalSince1970, at: 6)
        try statement.bind(limit, at: 7)

        var hits: [SearchHit] = []
        while try statement.step() {
            let moment = try Self.moment(from: statement)
            hits.append(SearchHit(moment: moment, snippet: statement.string(at: 9) ?? ""))
        }
        return hits
    }

    /// How many moments are saved.
    public func count() throws -> Int {
        try database.locked {
            let statement = try database.prepare("SELECT count(*) FROM moments")
            return try statement.step() ? statement.int(at: 0) : 0
        }
    }

    /// Reads columns 0 to 8 of a row back into a `Moment`.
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
