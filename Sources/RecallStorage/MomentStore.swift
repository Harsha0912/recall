import Foundation
import RecallCore

/// Saves moments in an encrypted database and finds them again with full-text search.
///
/// Use one store from one place at a time (for example, one actor). SQLite
/// itself is thread safe here, but keeping all calls in one place makes the
/// order of writes easy to reason about.
public final class MomentStore {
    /// Marks around matching words in `SearchHit.snippet`.
    public static let highlightStart = "**"
    public static let highlightEnd = "**"

    private let database: Database

    /// Opens the database at `databaseURL`, creating it on first use.
    ///
    /// The key comes from `keyStore`. If there is no key yet and no database
    /// yet, a new random key is made and saved there first. If the database
    /// already holds data but the key is gone, this throws
    /// `StorageError.keyMissingForExistingDatabase` instead.
    public init(databaseURL: URL, keyStore: KeyStore) throws {
        let key = try Self.key(for: databaseURL, from: keyStore)
        database = try Database(url: databaseURL, key: key)
        try database.execute("PRAGMA journal_mode = WAL")
        try Schema.migrate(database)
    }

    /// The saved key, or a new one when this is a brand new database.
    ///
    /// A new key for an existing file would fail with "wrong key" and, worse,
    /// replace nothing: the old key is still needed to read the old data. So
    /// a missing key next to a file with data is an error the user must see.
    private static func key(for databaseURL: URL, from keyStore: KeyStore) throws -> Data {
        if let key = try keyStore.readKey() {
            return key
        }
        if fileHasData(at: databaseURL) {
            throw StorageError.keyMissingForExistingDatabase(path: databaseURL.path)
        }
        return try keyStore.loadOrCreateKey()
    }

    /// True when the file exists and is not empty. An empty file can be left
    /// behind when the very first open failed, and it holds nothing to lose.
    private static func fileHasData(at url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        return size > 0
    }

    /// Saves one moment. The text should already be redacted.
    public func insert(_ moment: Moment) throws {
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

    /// Replaces the text, title, URL and `updatedAt` of a saved moment, found
    /// by its `id`. The start time stays. The text should already be redacted.
    public func update(_ moment: Moment) throws {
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
        let statement = try database.prepare("SELECT count(*) FROM moments")
        return try statement.step() ? statement.int(at: 0) : 0
    }

    /// Deletes every moment at or after `since`. Returns how many were deleted.
    ///
    /// This backs "delete the last N minutes", for when something private was on screen.
    @discardableResult
    public func deleteMoments(since: Date) throws -> Int {
        let statement = try database.prepare("DELETE FROM moments WHERE timestamp >= ?")
        try statement.bind(since.timeIntervalSince1970, at: 1)
        _ = try statement.step()
        return database.changes
    }

    /// Reads columns 0 to 8 of a row back into a `Moment`.
    private static func moment(from row: Statement) throws -> Moment {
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
