import Foundation

extension MomentStore {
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
