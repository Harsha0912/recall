import Foundation
import RecallCore
import RecallStorage

/// The audio of one stream since its last break, kept in memory so the
/// offline diarizer can label the whole stretch once it ends.
///
/// A stretch ends when a chunk does not follow straight on from the last one
/// (recording paused, or a chunk waited on disk because transcription fell
/// behind), when it reaches `maximumSeconds`, or when the recorder says it
/// stopped. Ten minutes of 16 kHz audio is about 38 MB.
struct SpeechStretch {
    /// The longest stretch. bench/ measured the offline diarizer on
    /// 10-minute recordings.
    static let maximumSeconds: TimeInterval = 600
    /// A chunk that starts within this much of the last chunk's end continues
    /// the stretch.
    static let allowedGap: TimeInterval = 1

    let startedAt: Date
    private(set) var endedAt: Date
    private(set) var samples: [Float] = []

    init(startedAt: Date) {
        self.startedAt = startedAt
        self.endedAt = startedAt
    }

    /// True when `chunk` follows on from this stretch and there is room for it.
    func canTake(_ chunk: AudioChunk) -> Bool {
        let followsOn = abs(chunk.startedAt.timeIntervalSince(endedAt)) <= Self.allowedGap
        let isFull = endedAt.timeIntervalSince(startedAt) >= Self.maximumSeconds
        return followsOn && !isFull
    }

    mutating func append(_ chunk: AudioChunk) {
        samples += chunk.samples
        endedAt = chunk.endedAt
    }
}

/// Runs the offline diarizer over a finished stretch and saves the new
/// speaker names of its transcript rows.
struct StretchRelabeler: Sendable {
    let diarizer: any Diarizer
    let stream: AudioStream
    let database: RecallDatabase

    /// The offline diarizer's turns, in seconds from the stretch's start.
    func turns(for stretch: SpeechStretch) async throws -> [SpeakerTurn] {
        try await diarizer.prepare()
        return try await diarizer.speakerTurns(samples: stretch.samples)
    }

    /// Renames the stretch's rows to follow `turns`. Returns how many changed.
    func apply(
        _ turns: [SpeakerTurn],
        to stretch: SpeechStretch,
        labels: inout SpeakerLabels
    ) throws -> Int {
        let records = try database.transcripts
            .segments(from: stretch.startedAt, to: stretch.endedAt)
            .filter { $0.stream == stream && !$0.text.isEmpty }
        let changed = SpeakerRelabel.changedRecords(
            records,
            turns: turns,
            stretchStart: stretch.startedAt,
            labels: &labels
        )
        try database.transcripts.updateSpeakers(of: changed)
        return changed.count
    }
}
