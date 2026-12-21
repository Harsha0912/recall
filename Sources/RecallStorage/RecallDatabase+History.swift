import Foundation

extension RecallDatabase {
    public func holdsHistory(before cutoff: Date) throws -> Bool {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT EXISTS (SELECT 1 FROM moments WHERE timestamp < ?1)
                    OR EXISTS (SELECT 1 FROM transcript_segments WHERE started_at < ?1)
                """
            )
            try statement.bind(cutoff.timeIntervalSince1970, at: 1)
            return try statement.step() && statement.int(at: 0) != 0
        }
    }
}
