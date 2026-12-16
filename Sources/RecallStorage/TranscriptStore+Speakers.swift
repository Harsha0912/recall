import Foundation

extension TranscriptStore {
    @discardableResult
    public func updateSpeakers(of records: [TranscriptRecord]) throws -> Int {
        try updateSpeakers(of: records, validating: {})
    }

    package func updateSpeakers(
        of records: [TranscriptRecord],
        validating validate: () throws -> Void
    ) throws -> Int {
        guard !records.isEmpty else { return 0 }
        return try database.inTransaction {
            try validate()
            var updated = 0
            let statement = try database.prepare(
                """
                UPDATE transcript_segments SET speaker = ?
                WHERE id = ? AND stream = ? AND started_at = ? AND ended_at = ?
                  AND text = ? AND audio_segment_id IS ?
                """
            )
            for record in records {
                guard let id = record.id else { continue }
                try statement.bind(record.speaker, at: 1)
                try statement.bind(id, at: 2)
                try statement.bind(record.stream.rawValue, at: 3)
                try statement.bind(record.startedAt, at: 4)
                try statement.bind(record.endedAt, at: 5)
                try statement.bind(record.text, at: 6)
                try statement.bind(record.audioSegmentID, at: 7)
                _ = try statement.step()
                updated += database.changes
                try statement.reset()
            }
            return updated
        }
    }
}
