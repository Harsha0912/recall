import Foundation

extension MomentStore {
    public func recordAway(from start: Date, to end: Date) throws {
        guard end > start else { return }
        try database.inWriteScope {
            let statement = try database.prepare(
                "INSERT INTO away (started_at, ended_at) VALUES (?1, ?2)"
            )
            try TimeRange.bind(start, end, to: statement)
            _ = try statement.step()
        }
    }

    public func awayStretches(from start: Date, to end: Date) throws -> [DateInterval] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT started_at, ended_at FROM away
                WHERE \(TimeRange.overlapsSQL) ORDER BY started_at
                """
            )
            try TimeRange.bind(start, end, to: statement)
            var stretches: [DateInterval] = []
            while try statement.step() {
                let started = statement.date(at: 0)
                let ended = max(started, statement.date(at: 1))
                stretches.append(DateInterval(start: started, end: ended))
            }
            return stretches
        }
    }
}
