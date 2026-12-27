import Foundation
import RecallCore

extension MomentStore {
    package func screenExcerptCandidate(at now: Date) throws -> Moment? {
        try database.locked {
            let shown = try shownSQL("m.")
            let statement = try database.prepare(
                """
                SELECT \(Self.columns) FROM moments AS m
                WHERE m.rowid = (
                    SELECT rowid FROM moments WHERE timestamp <= ?1
                    ORDER BY timestamp DESC, rowid DESC LIMIT 1
                ) AND m.updated_at IS NULL AND \(shown) AND \(Self.originalSQL("m."))
                """
            )
            try statement.bind(now, at: 1)
            guard try statement.step() else { return nil }
            let moment = try Self.moment(from: statement)
            let age = now.timeIntervalSince(moment.timestamp)
            guard (0...15).contains(age), !moment.bundleID.isEmpty else { return nil }
            return moment
        }
    }
}
