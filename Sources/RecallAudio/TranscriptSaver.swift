import Foundation
import RecallCore
import RecallStorage

public struct TranscriptSaver: Sendable {
    public let database: RecallDatabase

    public init(database: RecallDatabase) {
        self.database = database
    }

    public func save(
        _ records: [TranscriptRecord],
        stream: AudioStream,
        audioSegmentID: Int64?,
        startedAt: Date,
        endedAt: Date
    ) throws {
        var rows = records
        if rows.isEmpty, let audioSegmentID {
            rows = [
                TranscriptRecord(
                    audioSegmentID: audioSegmentID,
                    stream: stream,
                    startedAt: startedAt,
                    endedAt: endedAt,
                    text: ""
                )
            ]
        }
        guard !rows.isEmpty else { return }
        try database.inTransaction {
            if let audioSegmentID, records.contains(where: { !$0.text.isEmpty }) {
                try database.transcripts.deleteEmptyTranscripts(
                    audioSegmentID: audioSegmentID,
                    from: startedAt,
                    to: endedAt
                )
            }
            if let audioSegmentID,
                try database.transcripts.hasTranscript(
                    audioSegmentID: audioSegmentID,
                    from: startedAt,
                    to: endedAt
                )
            {
                return
            }
            for row in rows {
                try database.transcripts.insert(row)
            }
        }
    }

    public func isTranscribed(audioSegmentID: Int64, from start: Date, to end: Date) throws
        -> Bool
    {
        try database.transcripts.hasTranscript(audioSegmentID: audioSegmentID, from: start, to: end)
    }
}
