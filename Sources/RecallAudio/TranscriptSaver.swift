import Foundation
import RecallCore
import RecallStorage

public struct TranscriptSaver: Sendable {
    public let database: RecallDatabase

    public init(database: RecallDatabase) {
        self.database = database
    }

    struct SourceChanged: Error {}

    func requireSource(_ expected: AudioSegment?) throws {
        guard let expected else { return }
        guard let id = expected.id, let source = try database.audioSegments.segment(id: id),
            source.file == expected.file, source.stream == expected.stream,
            source.startedAt.timeIntervalSince1970 == expected.startedAt.timeIntervalSince1970,
            source.endedAt.timeIntervalSince1970 == expected.endedAt.timeIntervalSince1970
        else { throw SourceChanged() }
    }

    public func save(
        _ records: [TranscriptRecord],
        stream: AudioStream,
        audioSegment: AudioSegment?,
        startedAt: Date,
        endedAt: Date
    ) throws {
        _ = try saveReturningRows(
            records,
            stream: stream,
            audioSegment: audioSegment,
            startedAt: startedAt,
            endedAt: endedAt
        )
    }

    func saveReturningRows(
        _ records: [TranscriptRecord],
        stream: AudioStream,
        audioSegment: AudioSegment?,
        startedAt: Date,
        endedAt: Date
    ) throws -> [TranscriptRecord] {
        let audioSegmentID = audioSegment?.id
        guard records.allSatisfy({ $0.audioSegmentID == audioSegmentID && $0.stream == stream }),
            audioSegment == nil || audioSegment?.stream == stream
        else { throw SourceChanged() }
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
        guard !rows.isEmpty else { return [] }
        return try database.inTransaction {
            try requireSource(audioSegment)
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
                return []
            }
            return try rows.map { try database.transcripts.insert($0) }
        }
    }

    public func isTranscribed(audioSegmentID: Int64, from start: Date, to end: Date) throws
        -> Bool
    {
        try database.transcripts.hasTranscript(audioSegmentID: audioSegmentID, from: start, to: end)
    }
}
