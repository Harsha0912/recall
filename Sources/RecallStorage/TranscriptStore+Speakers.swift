import Foundation

extension TranscriptStore {
    /// Saves the `speaker` of each record, matched by `id`, in one
    /// transaction. Transcription uses it to rename speakers once a longer
    /// stretch of audio has been labelled again. Records without an `id` are
    /// skipped. The search index follows through the update trigger.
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
