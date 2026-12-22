import Foundation

struct CleanupBatch {
    static let longestStep: Duration = .milliseconds(40)
    static let largest = 500

    private(set) var size = 5

    mutating func adjust(after took: Duration) {
        size =
            took > Self.longestStep
            ? max(1, size / 2) : took < Self.longestStep / 3 ? min(Self.largest, size * 2) : size
    }
}

extension RecallDatabase {
    public func deleteText(startedBefore cutoff: Date) throws -> Int {
        try deleteText(startedBefore: cutoff, afterBatch: SearchIndexRewrite.letOthersIn)
    }

    func deleteText(
        startedBefore cutoff: Date,
        afterBatch: (Duration) throws -> Void
    ) throws -> Int {
        var deleted = 0
        let tables = [
            (name: "moments", key: "rowid", time: "timestamp"),
            (name: "transcript_segments", key: "id", time: "started_at"),
        ]
        for (name, key, time) in tables {
            var batch = CleanupBatch()
            while true {
                let start = ContinuousClock.now
                let removed = try inTransaction {
                    let statement = try database.prepare(
                        """
                        DELETE FROM \(name) WHERE \(key) IN (
                            SELECT \(key) FROM \(name) WHERE \(time) < ?1 ORDER BY \(time) LIMIT ?2)
                        """
                    )
                    try statement.bind(cutoff, at: 1)
                    try statement.bind(batch.size, at: 2)
                    let removed = try erasingInRewrite {
                        _ = try statement.step()
                        return database.changes
                    }
                    if removed > 0 { markPurgePending() }
                    return removed
                }
                deleted += removed
                if removed < batch.size { break }
                let took = ContinuousClock.now - start
                batch.adjust(after: took)
                try afterBatch(took)
            }
        }
        return deleted
    }
}
