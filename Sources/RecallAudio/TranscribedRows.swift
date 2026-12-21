import CryptoKit
import Foundation
import RecallCore
import RecallStorage

package struct TranscribedRows: Sendable {
    private struct Row: Equatable, Sendable {
        let source: Int64?
        let stream: AudioStream
        let start: Double
        let end: Double
        let speaker: String?
        let text: SHA256.Digest

        init(_ record: TranscriptRecord) {
            source = record.audioSegmentID
            stream = record.stream
            start = record.startedAt.timeIntervalSince1970
            end = record.endedAt.timeIntervalSince1970
            speaker = record.speaker
            text = SHA256.hash(data: Data(record.text.utf8))
        }
    }

    private var inserted: [Int64: Row] = [:]

    mutating func include(_ records: [TranscriptRecord]) {
        for record in records {
            guard let id = record.id, !record.text.isEmpty else { continue }
            inserted[id] = Row(record)
        }
    }

    mutating func include(_ other: TranscribedRows) {
        inserted.merge(other.inserted) { _, new in new }
    }

    package func contains(_ record: TranscriptRecord) -> Bool {
        guard let id = record.id, let original = inserted[id] else { return false }
        return original == Row(record)
    }
}
