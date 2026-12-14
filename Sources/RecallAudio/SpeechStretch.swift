import Foundation
import RecallCore
import RecallStorage

struct SpeechStretch {
    static let maximumSeconds: TimeInterval = 600
    static let allowedGap: TimeInterval = 1

    let startedAt: Date
    private(set) var endedAt: Date
    private(set) var samples: [Float] = []

    init(startedAt: Date) {
        self.startedAt = startedAt
        self.endedAt = startedAt
    }

    func canTake(_ chunk: AudioChunk) -> Bool {
        let followsOn = abs(chunk.startedAt.timeIntervalSince(endedAt)) <= Self.allowedGap
        let isFull = endedAt.timeIntervalSince(startedAt) >= Self.maximumSeconds
        return !chunk.startsNewStretch && followsOn && !isFull
    }

    mutating func append(_ chunk: AudioChunk) {
        let gap = chunk.startedAt.timeIntervalSince(endedAt)
        let gapSamples = Int((gap * Double(chunk.sampleRate)).rounded())
        if gapSamples > 0 {
            samples += [Float](repeating: 0, count: gapSamples)
        }
        samples += chunk.samples
        endedAt = chunk.endedAt
    }
}

struct StretchRelabeler: Sendable {
    let diarizer: any Diarizer
    let stream: AudioStream
    let database: RecallDatabase

    func turns(for stretch: SpeechStretch) async throws -> [SpeakerTurn] {
        try await diarizer.prepare()
        return try await diarizer.speakerTurns(samples: stretch.samples)
    }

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
