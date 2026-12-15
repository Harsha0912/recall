import Foundation

extension TranscriptStore {
    package func speechGroupStart(_ count: Int, before until: Date) throws -> Date? {
        try database.locked {
            let groups = try SpeechGroups(database, before: until)
            guard var start = try groups.next() else { return nil }
            if count == 1 {
                while let next = try groups.next() { start = next }
            } else {
                let trailing = try SpeechGroups(database, before: until)
                _ = try trailing.next()
                var seen = 1
                while try groups.next() != nil {
                    seen += 1
                    if seen > count, let next = try trailing.next() { start = next }
                }
            }
            return Date(timeIntervalSince1970: start)
        }
    }
}

private final class SpeechGroups {
    private let rows: Statement
    private var latestEnd = -Double.infinity

    init(_ database: Database, before until: Date) throws {
        rows = try database.prepare(
            """
            SELECT started_at, ended_at FROM transcript_segments
            WHERE started_at < ?1 AND text != ''
            ORDER BY started_at, ended_at
            """
        )
        try rows.bind(until, at: 1)
    }

    func next() throws -> Double? {
        while try rows.step() {
            let start = rows.double(at: 0)
            let gap = start - latestEnd
            latestEnd = max(latestEnd, rows.double(at: 1))
            if gap >= 300 { return start }
        }
        return nil
    }
}
