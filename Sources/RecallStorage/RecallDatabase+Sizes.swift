import Foundation

public struct DatabaseBytes: Equatable, Sendable {
    public var text: Int64
    public var vectors: Int64

    public init(text: Int64, vectors: Int64) {
        self.text = text
        self.vectors = vectors
    }
}

public struct RecentRows: Equatable, Sendable {
    public var oldest: Date?
    public var videoBytes: Int64 = 0
    public var audioBytes: Int64 = 0
    public var textRows = 0
    public var allTextRows = 0

    public init() {}
}

extension RecallDatabase {
    static let vectorTrees = [
        "embedding_vectors", "sqlite_autoindex_embedding_vectors_1",
        "moment_embeddings", "sqlite_autoindex_moment_embeddings_1",
        "moment_embeddings_by_vector",
        "transcript_embeddings", "sqlite_autoindex_transcript_embeddings_1",
    ]

    public func databaseBytes() throws -> DatabaseBytes {
        try database.locked {
            let used = try pragma("page_count") - pragma("freelist_count")
            let total = Int64(used) * Int64(try pragma("page_size"))
            let tree = try database.prepare(
                "SELECT coalesce(sum(pgsize), 0) FROM dbstat WHERE name = ? AND aggregate = TRUE"
            )
            var vectors: Int64 = 0
            for name in Self.vectorTrees {
                try tree.reset()
                try tree.bind(name, at: 1)
                if try tree.step() {
                    vectors += tree.int64(at: 0)
                }
            }
            return DatabaseBytes(text: max(0, total - vectors), vectors: vectors)
        }
    }

    public func recentRows(since start: Date) throws -> RecentRows {
        try database.locked {
            var rows = RecentRows()
            rows.videoBytes = try sum(
                "SELECT sum(bytes) FROM video_segments WHERE started_at >= ?",
                start
            )
            rows.audioBytes = try sum(
                "SELECT sum(bytes) FROM audio_segments WHERE started_at >= ?",
                start
            )
            rows.textRows = Int(
                try sum("SELECT count(*) FROM moments WHERE timestamp >= ?", start)
                    + sum("SELECT count(*) FROM transcript_segments WHERE started_at >= ?", start)
            )
            rows.allTextRows = Int(
                try sum("SELECT count(*) FROM moments", nil)
                    + sum("SELECT count(*) FROM transcript_segments", nil)
            )
            let oldest = try database.prepare(
                """
                SELECT min(first) FROM (
                    SELECT min(timestamp) AS first FROM moments
                    UNION ALL SELECT min(started_at) FROM transcript_segments
                    UNION ALL SELECT min(started_at) FROM video_segments
                    UNION ALL SELECT min(started_at) FROM audio_segments)
                """
            )
            if try oldest.step(), !oldest.isNull(at: 0) {
                rows.oldest = oldest.date(at: 0)
            }
            return rows
        }
    }

    public func newestRecording(notAfter end: Date) throws -> Date? {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT max(last) FROM (
                    SELECT max(timestamp) AS last FROM moments WHERE timestamp <= ?1
                    UNION ALL
                    SELECT max(started_at) FROM transcript_segments WHERE started_at <= ?1
                    UNION ALL SELECT max(started_at) FROM video_segments WHERE started_at <= ?1
                    UNION ALL SELECT max(started_at) FROM audio_segments WHERE started_at <= ?1
                    UNION ALL SELECT max(time) FROM pins WHERE time <= ?1)
                """
            )
            try statement.bind(end, at: 1)
            guard try statement.step(), !statement.isNull(at: 0) else { return nil }
            return statement.date(at: 0)
        }
    }

    public func textRecordTime(oldestPlus offset: Int) throws -> Date? {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT time FROM (
                    SELECT timestamp AS time FROM moments
                    UNION ALL
                    SELECT started_at AS time FROM transcript_segments
                ) ORDER BY time LIMIT 1 OFFSET ?
                """
            )
            try statement.bind(max(0, offset), at: 1)
            return try statement.step() ? statement.date(at: 0) : nil
        }
    }

    private func pragma(_ name: String) throws -> Int {
        let statement = try database.prepare("PRAGMA \(name)")
        return try statement.step() ? statement.int(at: 0) : 0
    }

    private func sum(_ sql: String, _ start: Date?) throws -> Int64 {
        let statement = try database.prepare(sql)
        if let start {
            try statement.bind(start, at: 1)
        }
        return try statement.step() ? statement.int64(at: 0) : 0
    }
}

extension MediaFolder {
    public func bytes(of kind: MediaKind) -> Int64 {
        let folder = root.appendingPathComponent(kind.rawValue, isDirectory: true)
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard
            let files = FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: keys
            )
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }
}
