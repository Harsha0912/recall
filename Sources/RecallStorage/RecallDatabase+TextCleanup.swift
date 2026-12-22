import Foundation

struct CleanupBatch {
    static let longestStep: Duration = .milliseconds(100)
    static let largest = 100

    private(set) var size = 5

    mutating func adjust(after took: Duration) {
        size =
            took > Self.longestStep
            ? max(1, size / 2) : took < Self.longestStep / 3 ? min(Self.largest, size * 2) : size
    }
}

extension RecallDatabase {
    public func deleteCopiesOfOldText(before cutoff: Date, copiesBefore copyCutoff: Date) throws
        -> (records: Int, frames: Int, videoSegments: [VideoSegment])
    {
        try inTransaction {
            let old = try database.prepare(
                """
                SELECT EXISTS (SELECT 1 FROM moments WHERE timestamp < ?1)
                    OR EXISTS (SELECT 1 FROM transcript_segments WHERE started_at < ?1)
                """
            )
            try old.bind(cutoff, at: 1)
            guard try old.step(), old.int(at: 0) != 0 else { return (0, 0, []) }
            try old.reset()
            let framesBefore = try video.frameCount()
            let copies = try deleteCopies(from: .distantPast, to: copyCutoff)
            if copies.moments > 0 { try markPurgePending() }
            return (
                copies.moments, framesBefore - (try video.frameCount()), copies.videoSegments
            )
        }
    }

    public func deleteText(startedBefore cutoff: Date) throws -> Int {
        try deleteText(startedBefore: cutoff, afterBatch: SearchIndexRewrite.letOthersIn)
    }

    func deleteText(
        startedBefore cutoff: Date,
        afterBatch: (Duration) throws -> Void
    ) throws -> Int {
        var deleted = 0
        var note: Data?
        isDeletingInBatches.withLock { $0 = true }
        defer { isDeletingInBatches.withLock { $0 = false } }
        let tables = [
            (name: "moments", key: "rowid", time: "timestamp"),
            (name: "transcript_segments", key: "id", time: "started_at"),
        ]
        for (name, key, time) in tables {
            var batch = CleanupBatch()
            while true {
                let start = ContinuousClock.now
                var erasing = Duration.zero
                let removed = try inTransaction {
                    let erasingStart = ContinuousClock.now
                    let statement = try database.prepare(
                        """
                        DELETE FROM \(name) WHERE \(key) IN (
                            SELECT \(key) FROM \(name) WHERE \(time) < ?1 ORDER BY \(time) LIMIT ?2)
                        """
                    )
                    try statement.bind(cutoff, at: 1)
                    try statement.bind(batch.size, at: 2)
                    _ = try statement.step()
                    let removed = database.changes
                    for index in Schema.searchIndexes {
                        try database.execute("INSERT INTO \(index)(\(index)) VALUES ('flush')")
                    }
                    erasing = ContinuousClock.now - erasingStart
                    if removed > 0 { note = try markPurgePending(replacing: note) }
                    return removed
                }
                deleted += removed
                if removed < batch.size { break }
                batch.adjust(after: erasing)
                try afterBatch(ContinuousClock.now - start)
            }
        }
        return deleted
    }
}
