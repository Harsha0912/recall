import Foundation
import RecallStorage

struct EndedMeeting: Sendable {
    var complete: Bool
    var segments: Set<AudioSegment.Identity> = []
}

struct HeardPiece: Sendable {
    var from: ContinuousClock.Instant
    var until: ContinuousClock.Instant

    func samples(after end: ContinuousClock.Instant) -> Int {
        guard until > end else { return 0 }
        let rate = Double(AudioChunk.transcriptionSampleRate)
        return Int(((until - max(from, end)) / .seconds(1) * rate).rounded(.up))
    }
}

struct MeetingClip: Sendable {
    var chunk: AudioChunk
    var outcome: SpeechOutcome?
    var heard: [HeardPiece]
    var samplesAfter: Int
    var discards = 0

    func ending(by end: ContinuousClock.Instant, shortest: TimeInterval)
        -> (chunk: AudioChunk?, cut: [Float])
    {
        let extra = heard.reduce(0) { $0 + $1.samples(after: end) } - samplesAfter
        guard extra > 0 else { return (chunk, []) }
        let kept = chunk.samples.count - extra
        guard kept >= Int(shortest * Double(chunk.sampleRate)) else { return (nil, chunk.samples) }
        var shorter = chunk
        shorter.samples = Array(chunk.samples[..<kept])
        return (shorter, Array(chunk.samples[kept...]))
    }
}
