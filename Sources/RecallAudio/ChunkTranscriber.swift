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

    func prepare() async throws {
        try await engine.prepare()
        try? await diarizer?.prepare()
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

    func words(in samples: [Float], stream: AudioStream, startedAt: Date) async throws
        -> [SpokenLine]
    {
        try await engine.prepare()
        let segments = try await engine.transcribe(samples: samples)
        let heard = Heard(segments: segments, speakerIDs: segments.map { _ in nil })
        return lines(from: heard, stream: stream, startedAt: startedAt)
    }

    func lines(from heard: Heard, stream: AudioStream, startedAt: Date) -> [SpokenLine] {
        heard.segments.compactMap { segment in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return SpokenLine(
                stream: stream,
                startedAt: startedAt.addingTimeInterval(segment.start),
                words: TranscriptRedactor.Spoken(
                    redactedText: redactor.redact(text),
                    endedAt: startedAt.addingTimeInterval(segment.end)
                )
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
        records(
            from: heard,
            stream: stream,
            startedAt: startedAt,
            audioEnd: audioEnd,
            audioSegmentID: audioSegmentID,
            labels: &labels,
            previous: &previous,
            around: [],
            wordsMayBeMissing: false
        )
    }

    func records(
        from heard: Heard,
        stream: AudioStream,
        startedAt: Date,
        audioEnd: Date,
        audioSegmentID: Int64?,
        labels: inout SpeakerLabels,
        previous: inout TranscriptRedactor.Spoken?,
        around: [SpokenLine],
        wordsMayBeMissing: Bool
    ) -> [TranscriptRecord] {
        let sameSide = around.filter { $0.stream == stream }
        let otherSide = around.filter { $0.stream != stream }
        var records: [TranscriptRecord] = []
        var previousStart = Date.distantPast
        for (segment, speakerID) in zip(heard.segments, heard.speakerIDs) {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let segmentStart = startedAt.addingTimeInterval(segment.start)
            let segmentEnd = startedAt.addingTimeInterval(segment.end)
            var before = previous
            if let line = Self.latest(of: sameSide, before: segmentStart),
                previous == nil || line.startedAt > previousStart
            {
                before = line.words
            }
            var masked = redactor.redact(text, startingAt: segmentStart, after: before)
            masked = redactor.redact(
                masked,
                startingAt: segmentStart,
                after: Self.latest(of: otherSide, before: segmentStart)?.words
            )
            if wordsMayBeMissing, records.isEmpty,
                !redactor.followsClosely(segmentStart, after: before)
            {
                masked = redactor.maskOpening(of: masked)
            }
            var hidden = masked
            for line in Self.older(of: otherSide, before: segmentStart) {
                let next = redactor.redact(hidden, startingAt: segmentStart, after: line.words)
                if redactor.carriesOn(masked, in: next) { hidden = next }
            }
            let storedStart =
                segmentStart < audioEnd
                ? segmentStart
                : max(
                    startedAt,
                    audioEnd.addingTimeInterval(-1 / Double(AudioChunk.transcriptionSampleRate))
                )
            records.append(
                TranscriptRecord(
                    audioSegmentID: audioSegmentID,
                    stream: stream,
                    startedAt: storedStart,
                    endedAt: min(segmentEnd, audioEnd),
                    speaker: labels.label(for: speakerID),
                    text: hidden
                )
            )
            previous = TranscriptRedactor.Spoken(redactedText: masked, endedAt: segmentEnd)
            previousStart = segmentStart
        }
        return records
    }

    private static func older(of lines: [SpokenLine], before start: Date) -> [SpokenLine] {
        let oldest = start.addingTimeInterval(-TranscriptRedactor.carriedSeconds)
        return lines.filter { $0.startedAt < start }
            .sorted { ($0.startedAt, $0.words.endedAt) < ($1.startedAt, $1.words.endedAt) }
            .dropLast()
            .filter { $0.words.endedAt >= oldest }
    }

    private static func latest(of lines: [SpokenLine], before start: Date) -> SpokenLine? {
        lines.filter { $0.startedAt < start }.max {
            ($0.startedAt, $0.words.endedAt) < ($1.startedAt, $1.words.endedAt)
        }
    }
}
