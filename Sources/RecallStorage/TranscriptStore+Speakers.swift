import Foundation

extension TranscriptStore {
    public func updateSpeakers(of records: [TranscriptRecord]) throws {
        guard !records.isEmpty else { return }
        try database.inTransaction {
            for record in records {
                guard let id = record.id else { continue }
                let statement = try database.prepare(
                    "UPDATE transcript_segments SET speaker = ? WHERE id = ?"
                )
                try statement.bind(record.speaker, at: 1)
                try statement.bind(id, at: 2)
                _ = try statement.step()
            }
        }
    }
}
