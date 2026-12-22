import Foundation
import RecallCore

extension MomentStore {
    package func moment(id: UUID) throws -> Moment? {
        try database.locked {
            let shown = try shownSQL("m.")
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM moments AS m WHERE m.id = ?1 AND \(shown)"
            )
            try statement.bind(id.uuidString, at: 1)
            return try statement.step() ? Self.moment(from: statement) : nil
        }
    }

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
