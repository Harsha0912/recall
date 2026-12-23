import Foundation
import RecallCore

package struct PresentRows: Sendable {
    fileprivate(set) var moments: Set<UUID> = []
    fileprivate(set) var emptied: Set<UUID> = []
    fileprivate(set) var transcripts: [Int64: TranscriptRecord] = [:]

    package func has(_ id: UUID, wasEmptied: Bool = false) -> Bool {
        moments.contains(id) && (wasEmptied || !emptied.contains(id))
    }

    package func has(_ moment: Moment) -> Bool {
        has(moment.id, wasEmptied: moment.isEmptied)
    }

    package func has(_ record: TranscriptRecord) -> Bool {
        guard let id = record.id, let saved = transcripts[id] else { return false }
        return saved.isSameSpeech(as: record)
    }
}

extension TranscriptRecord {
    package func isSameSpeech(as other: TranscriptRecord) -> Bool {
        id == other.id && stream == other.stream && startedAt == other.startedAt
            && endedAt == other.endedAt && text == other.text
    }
}

extension RecallDatabase {
    package func present(moments ids: [UUID], transcripts: [Int64]) throws -> PresentRows {
        var rows = PresentRows()
        guard !ids.isEmpty || !transcripts.isEmpty else { return rows }
        return try database.locked {
            let statement = try database.prepare(
                """
                SELECT m.id, NULL, NULL, \(EmptiedPage.sql("m")), 0, NULL, NULL, 1 FROM moments AS m
                WHERE m.id IN (SELECT value FROM json_each(?1)) AND \(moments.shownSQL("m."))
                UNION ALL
                SELECT \(TranscriptStore.columns), 0 FROM transcript_segments
                WHERE id IN (SELECT value FROM json_each(?2))
                """
            )
            let quoted = ids.map { "\"\($0.uuidString)\"" }.joined(separator: ",")
            try statement.bind("[\(quoted)]", at: 1)
            try statement.bind("[\(transcripts.map(String.init).joined(separator: ","))]", at: 2)
            while try statement.step() {
                if statement.int(at: 7) == 0 {
                    rows.transcripts[statement.int64(at: 0)] =
                        try TranscriptStore.record(from: statement)
                } else if let id = statement.string(at: 0).flatMap(UUID.init(uuidString:)) {
                    rows.moments.insert(id)
                    if statement.int(at: 3) == 1 { rows.emptied.insert(id) }
                }
            }
            return rows
        }
    }
}
