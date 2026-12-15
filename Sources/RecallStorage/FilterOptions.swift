import Foundation

extension MomentStore {
    public func appCount(from start: Date, to end: Date) throws -> Int {
        try database.locked {
            let shown = try shownSQL("")
            let statement = try database.prepare(
                """
                SELECT count(DISTINCT app_name) FROM moments
                WHERE app_name != '' AND timestamp >= ?1 AND timestamp < ?2
                AND \(shown)
                """
            )
            try statement.bind(start, at: 1)
            try statement.bind(end, at: 2)
            return try statement.step() ? statement.int(at: 0) : 0
        }
    }

    public func pageAddresses(
        from start: Date,
        to end: Date,
        limit: Int
    ) throws -> [(url: String, seenAt: Date)] {
        try database.locked {
            let shown = try shownSQL("")
            let statement = try database.prepare(
                """
                SELECT url, min(timestamp) FROM moments
                WHERE url IS NOT NULL AND timestamp >= ?1 AND timestamp < ?2
                AND \(shown)
                GROUP BY url ORDER BY min(timestamp) DESC LIMIT ?3
                """
            )
            try statement.bind(start, at: 1)
            try statement.bind(end, at: 2)
            try statement.bind(limit, at: 3)
            var pages: [(url: String, seenAt: Date)] = []
            while try statement.step() {
                guard let url = statement.string(at: 0) else { continue }
                pages.append((url, Date(timeIntervalSince1970: statement.double(at: 1))))
            }
            return pages
        }
    }

    public func windowVisits(
        from start: Date,
        to end: Date,
        limit: Int,
        mentioning words: [String] = []
    ) throws -> [WindowVisit] {
        try database.locked {
            let shown = try shownSQL("")
            let statement = try database.prepare(
                """
                SELECT app_name, window_title, url,
                       min(timestamp), max(coalesce(updated_at, timestamp)) AS last_seen
                FROM moments WHERE \(Self.overlapsSQL)
                AND \(MentionFilter.sql(firstParameter: 4)) AND \(shown)
                GROUP BY app_name, window_title, url ORDER BY last_seen DESC LIMIT ?3
                """
            )
            try statement.bind(start, at: 1)
            try statement.bind(end, at: 2)
            try statement.bind(limit, at: 3)
            try MentionFilter.bind(words, to: statement, from: 4)
            var visits: [WindowVisit] = []
            while try statement.step() {
                visits.append(
                    WindowVisit(
                        app: statement.string(at: 0) ?? "",
                        windowTitle: statement.string(at: 1) ?? "",
                        url: statement.string(at: 2),
                        firstSeen: Date(timeIntervalSince1970: statement.double(at: 3)),
                        lastSeen: Date(timeIntervalSince1970: statement.double(at: 4))
                    )
                )
            }
            return visits
        }
    }

    public func windowSpans(from start: Date, to end: Date) throws -> [WindowVisit] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT timestamp, coalesce(updated_at, timestamp), app_name, window_title
                FROM moments WHERE \(Self.overlapsSQL) ORDER BY timestamp
                """
            )
            try TimeRange.bind(start, end, to: statement)
            var spans: [WindowVisit] = []
            while try statement.step() {
                spans.append(
                    WindowVisit(
                        app: statement.string(at: 2) ?? "",
                        windowTitle: statement.string(at: 3) ?? "",
                        url: nil,
                        firstSeen: Date(timeIntervalSince1970: statement.double(at: 0)),
                        lastSeen: Date(timeIntervalSince1970: statement.double(at: 1))
                    )
                )
            }
            return spans
        }
    }

    public func appNames(limit: Int) throws -> [String] {
        try database.locked {
            let shown = try shownSQL("")
            let statement = try database.prepare(
                """
                SELECT app_name FROM moments WHERE app_name != '' AND \(shown)
                GROUP BY app_name ORDER BY max(timestamp) DESC LIMIT ?
                """
            )
            try statement.bind(limit, at: 1)
            var names: [String] = []
            while try statement.step() {
                if let name = statement.string(at: 0) { names.append(name) }
            }
            return names
        }
    }
}

extension TranscriptStore {
    public func speakerNames(limit: Int) throws -> [String] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT speaker FROM transcript_segments
                WHERE speaker IS NOT NULL AND speaker != ''
                GROUP BY speaker ORDER BY max(started_at) DESC LIMIT ?
                """
            )
            try statement.bind(limit, at: 1)
            var names: [String] = []
            while try statement.step() {
                if let name = statement.string(at: 0) { names.append(name) }
            }
            return names
        }
    }
}

public struct WindowVisit: Codable, Equatable, Sendable {
    public var app: String
    public var windowTitle: String
    public var url: String?
    public var firstSeen: Date
    public var lastSeen: Date
}
