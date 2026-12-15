import Foundation
import RecallCore

extension MomentStore {
    public func appCount(from start: Date, to end: Date) throws -> Int {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT count(DISTINCT app_name) FROM moments
                WHERE app_name != '' AND timestamp >= ?1 AND timestamp < ?2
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
            let statement = try database.prepare(
                """
                SELECT url, min(timestamp) FROM moments
                WHERE url IS NOT NULL AND timestamp >= ?1 AND timestamp < ?2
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
            let statement = try database.prepare(
                """
                SELECT app_name, window_title, url, bundle_id,
                       min(timestamp), max(coalesce(updated_at, timestamp)) AS last_seen
                FROM moments WHERE \(Self.overlapsSQL)
                AND \(MentionFilter.sql(firstParameter: 4))
                GROUP BY app_name, window_title, url ORDER BY last_seen DESC LIMIT ?3
                """
            )
            try statement.bind(start, at: 1)
            try statement.bind(end, at: 2)
            try statement.bind(limit, at: 3)
            try MentionFilter.bind(words, to: statement, from: 4)
            struct WindowKey: Hashable {
                let app: String
                let title: String
                let url: String?
            }
            var positions: [WindowKey: Int] = [:]
            var visits: [WindowVisit] = []
            while try statement.step() {
                let app = statement.string(at: 0) ?? ""
                let title = MessagesTitle.maskingPhones(
                    in: statement.string(at: 1) ?? "",
                    app: app,
                    bundleID: statement.string(at: 3) ?? ""
                )
                let url = statement.string(at: 2)
                let first = Date(timeIntervalSince1970: statement.double(at: 4))
                let key = WindowKey(app: app, title: title, url: url)
                if let index = positions[key] {
                    visits[index].firstSeen = min(visits[index].firstSeen, first)
                    continue
                }
                positions[key] = visits.count
                visits.append(
                    WindowVisit(
                        app: app,
                        windowTitle: title,
                        url: url,
                        firstSeen: first,
                        lastSeen: Date(timeIntervalSince1970: statement.double(at: 5))
                    )
                )
            }
            return visits
        }
    }

    public func appNames(limit: Int) throws -> [String] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT app_name FROM moments WHERE app_name != ''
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
