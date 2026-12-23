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
                       max(min(timestamp), ?1), min(max(coalesce(updated_at, timestamp)), ?2)
                FROM moments WHERE \(Self.overlapsSQL)
                AND \(MentionFilter.sql(firstParameter: 4)) AND \(shown)
                GROUP BY app_name, window_title, url
                ORDER BY max(coalesce(updated_at, timestamp)) DESC LIMIT ?3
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

    public func appNames(limit: Int) throws -> [String] {
        try appNames(limit: limit, rowsPerPage: NewestNames.rowsPerPage) { usleep(500) }
    }

    func appNames(
        limit: Int,
        rowsPerPage: Int,
        betweenPages: () throws -> Void
    ) throws -> [String] {
        let (shown, version, deletions, known) = try database.locked {
            let version = try database.otherConnectionsVersion()
            let deletions = try database.deletions()
            let known = hidden.isEmpty ? database.knownApps[leavesOutEmptied] : nil
            let current = known?.version == version && known?.deletions == deletions
            return (try shownSQL(""), version, deletions, current ? known : nil)
        }
        let found = try NewestNames.read(
            from: database,
            rows: """
                SELECT app_name AS name, timestamp AS time, updated_at - timestamp AS span,
                       rowid AS row_number, (\(shown)) AS visible
                FROM moments WHERE rowid > ?1 ORDER BY rowid LIMIT ?2
                """,
            continuing: known?.names ?? NewestNames(),
            rowsPerPage: rowsPerPage,
            betweenPages: betweenPages
        )
        try database.locked {
            database.momentSpan.count(longest: found.longest, version: version)
            guard hidden.isEmpty else { return }
            let unchanged = try database.deletions() == deletions
            database.knownApps[leavesOutEmptied] =
                unchanged ? KnownApps(names: found, version: version, deletions: deletions) : nil
        }
        return found.names(limit: limit)
    }
}

extension TranscriptStore {
    public func speakerNames(limit: Int) throws -> [String] {
        try NewestNames.read(
            from: database,
            rows: """
                SELECT speaker AS name, started_at AS time, NULL AS span, id AS row_number,
                       1 AS visible
                FROM transcript_segments WHERE id > ?1 ORDER BY id LIMIT ?2
                """
        ).names(limit: limit)
    }
}

public struct WindowVisit: Codable, Equatable, Sendable {
    public var app: String
    public var windowTitle: String
    public var url: String?
    public var firstSeen: Date
    public var lastSeen: Date
}
