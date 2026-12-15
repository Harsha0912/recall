import Foundation
import RecallCore
import RecallStorage

public struct ChunkTranscriber: Sendable {
    public struct Heard: Sendable {
        public var segments: [TranscriptSegment]
        public var speakerIDs: [String?]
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

    public func records(
        from heard: Heard,
        stream: AudioStream,
        startedAt: Date,
        audioEnd: Date = .distantFuture,
        audioSegmentID: Int64?,
        labels: inout SpeakerLabels,
        previous: inout TranscriptRedactor.Spoken?
    ) -> [TranscriptRecord] {
        var records: [TranscriptRecord] = []
        for (segment, speakerID) in zip(heard.segments, heard.speakerIDs) {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let segmentStart = startedAt.addingTimeInterval(segment.start)
            let segmentEnd = startedAt.addingTimeInterval(segment.end)
            let storedEnd = segmentStart < audioEnd ? min(segmentEnd, audioEnd) : segmentEnd
            let masked = redactor.redact(text, startingAt: segmentStart, after: previous)
            records.append(
                TranscriptRecord(
                    audioSegmentID: audioSegmentID,
                    stream: stream,
                    startedAt: segmentStart,
                    endedAt: storedEnd,
                    speaker: labels.label(for: speakerID),
                    text: masked
                )
            )
            previous = TranscriptRedactor.Spoken(redactedText: masked, endedAt: segmentEnd)
        }
        return records
    }
}
