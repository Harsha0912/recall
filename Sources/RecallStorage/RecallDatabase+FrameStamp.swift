import Foundation

package struct FrameStamp: Equatable, Sendable {
    let values: [Int64]
}

extension RecallDatabase {
    package func frameStamp(from start: Date, to end: Date) throws -> FrameStamp {
        let shown = try video.shownSQL()
        let reach = start.addingTimeInterval(-MomentStore.onScreenLimit)
        let link = end.addingTimeInterval(PendingMediaRows.momentLinkAllowance)
        let queries: [(sql: String, lower: Date, upper: Date)] = [
            (
                "SELECT count(*), coalesce(sum(id), 0), coalesce(sum(moment_rowid), 0) FROM frames "
                    + "WHERE (\(shown)) AND captured_at >= ?1 AND captured_at < ?2",
                start, end
            ),
            (
                "SELECT count(*), coalesce(sum(rowid), 0), 0 FROM moments "
                    + "WHERE timestamp >= ?1 AND timestamp < ?2",
                reach, link
            ),
            (
                "SELECT count(*), coalesce(sum(rowid), 0), 0 FROM away "
                    + "WHERE started_at < ?2 AND ended_at >= ?1",
                reach, end
            ),
        ]
        return try database.locked {
            var values: [Int64] = []
            for query in queries {
                let statement = try database.prepare(query.sql)
                try TimeRange.bind(query.lower, query.upper, to: statement)
                guard try statement.step() else { continue }
                values += [statement.int64(at: 0), statement.int64(at: 1), statement.int64(at: 2)]
            }
            return FrameStamp(values: values)
        }
    }
}
