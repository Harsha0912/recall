import Foundation

public final class RecallDatabase: @unchecked Sendable {
    public let moments: MomentStore
    public let audioSegments: AudioSegmentStore
    public let transcripts: TranscriptStore
    public let video: VideoStore
    public let embeddings: EmbeddingStore
    public let digests: DigestStore

    let database: Database
    let purgeMarker: URL
    let purgeRunning = NSLock()

    public init(databaseURL: URL, keyStore: KeyStore) throws {
        database = try Self.connect(databaseURL: databaseURL, keyStore: keyStore)
        purgeMarker = URL(fileURLWithPath: databaseURL.path + "-purge-pending")
        moments = MomentStore(database: database)
        audioSegments = AudioSegmentStore(database: database)
        transcripts = TranscriptStore(database: database)
        video = VideoStore(database: database)
        embeddings = EmbeddingStore(database: database)
        digests = DigestStore(database: database)
    }

    public func inTransaction<Result>(_ body: () throws -> Result) throws -> Result {
        try database.inTransaction(body)
    }

    public func schemaVersion() throws -> Int {
        try database.locked { try Schema.version(of: database) }
    }

    static func connect(databaseURL: URL, keyStore: KeyStore) throws -> Database {
        let key = try key(for: databaseURL, from: keyStore)
        return try ProcessLock.schema.held(in: databaseURL.deletingLastPathComponent()) {
            let database = try Database(url: databaseURL, key: key)
            try database.execute("PRAGMA journal_mode = WAL")
            try Schema.migrate(database)
            return database
        }
    }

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

    private static func fileHasData(at url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        return size > 0
    }
}
