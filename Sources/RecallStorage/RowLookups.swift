import Foundation
import RecallCore

extension MomentStore {
    public func moments(rowIDs: [Int64]) throws -> [Int64: Moment] {
        guard !rowIDs.isEmpty else { return [:] }
        return try database.locked {
            let shown = try shownSQL("m.")
            let placeholders = Array(repeating: "?", count: rowIDs.count).joined(separator: ", ")
            let statement = try database.prepare(
                """
                SELECT \(Self.columns), m.rowid
                FROM moments AS m WHERE m.rowid IN (\(placeholders)) AND \(shown)
                """
            )
            for (index, rowID) in rowIDs.enumerated() {
                try statement.bind(rowID, at: Int32(index + 1))
            }
            var found: [Int64: Moment] = [:]
            while try statement.step() {
                found[statement.int64(at: 9)] = try Self.moment(from: statement)
            }
            return found
        }
    }

    package func pageTimes(of id: UUID, from start: Date, to end: Date) throws -> PageTimes {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT timestamp, updated_at, id = ?3 FROM moments
                WHERE timestamp >= ?1 AND timestamp < ?2
                    AND (id = ?3 OR \(Self.originalSQL("")))
                ORDER BY timestamp
                """
            )
            try TimeRange.bind(start, end, to: statement)
            try statement.bind(id.uuidString, at: 3)
            var times = PageTimes()
            while try statement.step() {
                if statement.int(at: 2) == 1 {
                    times.lastChange = statement.isNull(at: 1) ? nil : statement.date(at: 1)
                } else if times.next == nil {
                    times.next = statement.date(at: 0)
                }
            }
            return times
        }
    }
}

package struct PageTimes: Equatable, Sendable {
    package var lastChange: Date?
    package var next: Date?
}

extension TranscriptStore {
    public func segments(ids: [Int64]) throws -> [Int64: TranscriptRecord] {
        guard !ids.isEmpty else { return [:] }
        return try database.locked {
            let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM transcript_segments WHERE id IN (\(placeholders))"
            )
            for (index, id) in ids.enumerated() {
                try statement.bind(id, at: Int32(index + 1))
            }
            var found: [Int64: TranscriptRecord] = [:]
            while try statement.step() {
                let record = try Self.record(from: statement)
                found[statement.int64(at: 0)] = record
            }
            return found
        }
    }
}
