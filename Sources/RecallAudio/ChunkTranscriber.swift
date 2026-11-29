import Foundation
import RecallCore
import RecallStorage

/// Turns one piece of audio into transcript records that are ready to save.
///
/// The order is fixed: the engine writes the text, the diarizer says who
/// spoke when, each segment gets the speaker who talked longest during it,
/// times become wall-clock times, and the text is redacted. The live
/// pipeline, `recall transcribe` and the catch-up of saved audio all use
/// this, so they all save the same thing.
public struct ChunkTranscriber: Sendable {
    /// What the engine and diarizer found in one chunk, before speaker names.
    public struct Heard: Sendable {
        public var segments: [TranscriptSegment]
        /// One diarizer ID per segment, nil where nobody was matched.
        public var speakerIDs: [String?]
        /// Why speaker labels are missing, when the diarizer failed. The text
        /// is kept anyway.
        public var diarizerFailure: String?
    }

    public let engine: any TranscriptionEngine
    public let diarizer: (any Diarizer)?
    public let redactor: TranscriptRedactor

    public init(
        engine: any TranscriptionEngine,
        diarizer: (any Diarizer)?,
        redactor: TranscriptRedactor = TranscriptRedactor()
    ) {
        self.engine = engine
        self.diarizer = diarizer
        self.redactor = redactor
    }

    /// Runs the engine, then the diarizer. Throws only when the engine fails.
    /// The diarizer is skipped when the engine heard nothing, which saves
    /// work on silent audio.
    public func listen(to samples: [Float]) async throws -> Heard {
        try await engine.prepare()
        let segments = try await engine.transcribe(samples: samples)
        guard !segments.isEmpty, let diarizer else {
            return Heard(segments: segments, speakerIDs: segments.map { _ in nil })
        }
        do {
            try await diarizer.prepare()
            let turns = try await diarizer.speakerTurns(samples: samples)
            let speakerIDs = SpeakerAssignment.speakerIDs(for: segments, turns: turns)
            return Heard(segments: segments, speakerIDs: speakerIDs)
        } catch {
            return Heard(
                segments: segments,
                speakerIDs: segments.map { _ in nil },
                diarizerFailure: error.localizedDescription
            )
        }
    }

    /// Names the speakers and turns chunk times into wall-clock times.
    ///
    /// `labels` is kept by the caller between chunks, so the same voice keeps
    /// the same name. Segments whose text is empty after trimming are dropped.
    public func records(
        from heard: Heard,
        stream: AudioStream,
        startedAt: Date,
        audioSegmentID: Int64?,
        labels: inout SpeakerLabels
    ) -> [TranscriptRecord] {
        var records: [TranscriptRecord] = []
        for (segment, speakerID) in zip(heard.segments, heard.speakerIDs) {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            records.append(
                TranscriptRecord(
                    audioSegmentID: audioSegmentID,
                    stream: stream,
                    startedAt: startedAt.addingTimeInterval(segment.start),
                    endedAt: startedAt.addingTimeInterval(segment.end),
                    speaker: labels.label(for: speakerID),
                    text: redactor.redact(text)
                )
            )
        }
        return records
    }
}
