import Foundation
import RecallStorage

package struct TranscribedRows: Sendable {
    private var inserted: [Int64: TranscriptRecord] = [:]

    mutating func include(_ records: [TranscriptRecord]) {
        for var record in records {
            guard let id = record.id, !record.text.isEmpty else { continue }
            record.startedAt = Date(timeIntervalSince1970: record.startedAt.timeIntervalSince1970)
            record.endedAt = Date(timeIntervalSince1970: record.endedAt.timeIntervalSince1970)
            inserted[id] = record
        }
    }

    func contains(_ record: TranscriptRecord) -> Bool {
        guard let id = record.id else { return false }
        return inserted[id] == record
    }

    package func containsAfterRelabeling(_ record: TranscriptRecord) -> Bool {
        guard let id = record.id, var saved = inserted[id] else { return false }
        if let label = record.speaker, SpeakerLabels.isNumbered(label) {
            saved.speaker = label
        }
        return saved == record
    }
}
