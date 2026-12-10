import Foundation

extension MomentStore {
    /// Each page address seen in the range once, with the last time it was seen, newest first.
    public func pageAddresses(
        from start: Date,
        to end: Date,
        limit: Int
    ) throws -> [(url: String, seenAt: Date)] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT url, max(timestamp) FROM moments
                WHERE url IS NOT NULL AND timestamp >= ?1 AND timestamp < ?2
                GROUP BY url ORDER BY max(timestamp) DESC LIMIT ?3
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
