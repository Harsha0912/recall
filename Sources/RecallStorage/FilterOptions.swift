import Foundation

// The search page offers the apps and speakers it has seen as filter
// choices. These read those lists straight from the tables.

extension MomentStore {
    /// The names of apps with saved screen text, the most recently seen
    /// first, at most `limit` of them.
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
    /// The speaker labels in saved transcripts, the most recently heard
    /// first, at most `limit` of them. Segments with no label are skipped.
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
