import Foundation

/// The one encrypted database file, opened once, and the stores that read
/// and write its tables.
///
/// Every store shares this one connection, so "delete the last 5 minutes"
/// can change all tables in one transaction. The stores lock the connection
/// for each call, so recorders on different threads can share them.
///
///     let database = try RecallDatabase(databaseURL: url, keyStore: keyStore)
///     try database.moments.insert(moment)
///     try database.transcripts.search("budget")
public final class RecallDatabase: @unchecked Sendable {
    public let moments: MomentStore
    public let audioSegments: AudioSegmentStore
    public let transcripts: TranscriptStore
    public let video: VideoStore
    /// Vectors for meaning search.
    public let embeddings: EmbeddingStore

    private let database: Database

    /// Opens the database at `databaseURL`, creating it on first use, and
    /// upgrades it to the latest schema.
    ///
    /// The key comes from `keyStore`. If there is no key yet and no database
    /// yet, a new random key is made and saved there first. If the database
    /// already holds data but the key is gone, this throws
    /// `StorageError.keyMissingForExistingDatabase` instead.
    public init(databaseURL: URL, keyStore: KeyStore) throws {
        database = try Self.connect(databaseURL: databaseURL, keyStore: keyStore)
        moments = MomentStore(database: database)
        audioSegments = AudioSegmentStore(database: database)
        transcripts = TranscriptStore(database: database)
        video = VideoStore(database: database)
        embeddings = EmbeddingStore(database: database)
    }

    /// Runs `body` in one transaction: either every change in it is kept or
    /// none is. Other threads wait until it finishes.
    public func inTransaction<Result>(_ body: () throws -> Result) throws -> Result {
        try database.inTransaction(body)
    }

    /// The schema version of the open file. `Schema.latestVersion` after open.
    public func schemaVersion() throws -> Int {
        try database.locked { try Schema.version(of: database) }
    }

    /// Opens, unlocks and migrates one connection.
    ///
    /// Two processes can open the same old file at once, for example the app
    /// and `recall mcp` at login. `ProcessLock.schema` makes the second wait
    /// until the first has switched the file to WAL and upgraded it, and
    /// `Schema.migrate` re-reads the version inside its transaction too.
    static func connect(databaseURL: URL, keyStore: KeyStore) throws -> Database {
        let key = try key(for: databaseURL, from: keyStore)
        return try ProcessLock.schema.held(in: databaseURL.deletingLastPathComponent()) {
            let database = try Database(url: databaseURL, key: key)
            try database.execute("PRAGMA journal_mode = WAL")
            try Schema.migrate(database)
            return database
        }
    }

    /// The saved key, or a new one when this is a brand new database.
    ///
    /// A new key for an existing file would fail with "wrong key" and, worse,
    /// replace nothing: the old key is still needed to read the old data. So
    /// a missing key next to a file with data is an error the user must see.
    ///
    /// Deciding to make a key happens under `ProcessLock.keyCreation`, so a second
    /// process starting at the same moment waits, then reads the first
    /// one's key instead of making its own.
    private static func key(for databaseURL: URL, from keyStore: KeyStore) throws -> Data {
        if let key = try keyStore.readKey(named: .database) {
            return key
        }
        return try ProcessLock.keyCreation.held(in: databaseURL.deletingLastPathComponent()) {
            if let key = try keyStore.readKey(named: .database) {
                return key
            }
            if fileHasData(at: databaseURL) {
                throw StorageError.keyMissingForExistingDatabase(path: databaseURL.path)
            }
            return try keyStore.loadOrCreateKey(named: .database)
        }
    }

    /// True when the file exists and is not empty. An empty file can be left
    /// behind when the very first open failed, and it holds nothing to lose.
    private static func fileHasData(at url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        return size > 0
    }
}
