import Foundation

extension TranscriptStore {
    package func speechGroupStart(_ count: Int, before until: Date) throws -> Date? {
        try database.locked {
            if count == 1 {
                return try NewestSpeech(database, before: until).lastGroupStart()
            }
            let groups = try SpeechGroups(database, before: until)
            guard var start = try groups.next() else { return nil }
            let trailing = try SpeechGroups(database, before: until)
            _ = try trailing.next()
            var seen = 1
            while try groups.next() != nil {
                seen += 1
                if seen > count, let next = try trailing.next() { start = next }
            }
            return Date(timeIntervalSince1970: start)
        }
    }
}

private final class NewestSpeech {
    private let rows: Statement
    private let bridge: Statement

    init(_ database: Database, before until: Date) throws {
        rows = try database.prepare(
            """
            SELECT started_at, ended_at FROM transcript_segments
            WHERE started_at < ?1 AND text != ''
            ORDER BY started_at DESC
            """
        )
        try rows.bind(until, at: 1)
        bridge = try database.prepare(
            """
            SELECT started_at FROM transcript_segments
            WHERE started_at < ?1 AND ?1 - ended_at < 300 AND text != ''
            ORDER BY started_at DESC LIMIT 1
            """
        )
    }

    func lastGroupStart() throws -> Date? {
        guard try rows.step() else { return nil }
        var candidate = rows.double(at: 0)
        while try rows.step() {
            let start = rows.double(at: 0)
            guard start < candidate else { continue }
            if candidate - rows.double(at: 1) < 300 {
                candidate = start
            } else if let earlier = try bridging(candidate) {
                candidate = earlier
            } else {
                break
            }
        }
        return candidate.isFinite ? Date(timeIntervalSince1970: candidate) : nil
    }

    private func bridging(_ start: Double) throws -> Double? {
        try bridge.reset()
        try bridge.bind(start, at: 1)
        return try bridge.step() ? bridge.double(at: 0) : nil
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
