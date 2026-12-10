import Foundation
import RecallCore
import RecallStorage

/// Saves the transcript of one piece of audio in one transaction.
///
/// When the audio came from a saved audio segment and held no speech, it
/// saves one row with empty text instead, which marks the segment as done
/// so the catch-up does not transcribe it again.
public struct TranscriptSaver: Sendable {
    public let database: RecallDatabase

    public init(database: RecallDatabase) {
        self.database = database
    }

    /// Saves `records`, or the empty marker row when there are none.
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
            for row in rows {
                try database.transcripts.insert(row)
            }
        }
    }

    /// True when this part of a saved segment already has a transcript.
    public func isTranscribed(audioSegmentID: Int64, from start: Date, to end: Date) throws
        -> Bool
    {
        try database.transcripts.hasTranscript(audioSegmentID: audioSegmentID, from: start, to: end)
    }
}
