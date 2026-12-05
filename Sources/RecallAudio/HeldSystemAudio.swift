import Foundation

struct HeldSystemAudio: Sendable {
    static let longestHold: TimeInterval = 10
    static let filterSettleTime: TimeInterval = 2
    private static let rate = Double(AudioChunk.transcriptionSampleRate)
    private static let mostSamples = Int(longestHold * rate)

    private var pieces: [AudioSamples] = []
    private var heldSamples = 0
    private var keptFrom: Date

    init(keptFrom: Date) {
        self.keptFrom = keptFrom
    }

    var oldest: Date? {
        pieces.map(\.startedAt).min()
    }

    var heldSeconds: TimeInterval {
        Double(heldSamples) / Self.rate
    }

    mutating func hold(_ piece: AudioSamples) {
        guard piece.startedAt >= keptFrom, !piece.samples.isEmpty else { return }
        pieces.append(piece)
        heldSamples += piece.samples.count
        while heldSamples > Self.mostSamples, !pieces.isEmpty {
            heldSamples -= pieces.removeFirst().samples.count
        }
    }

    mutating func release(
        surveyedAt: Date,
        suspectFrom: Date? = nil,
        dropping silenced: [ClosedRange<Date>] = []
    ) -> [AudioSamples] {
        let cleared = min(surveyedAt, suspectFrom ?? surveyedAt)
        let count = pieces.prefix { $0.endedAt <= cleared }.count
        let released = pieces.prefix(count).filter { !$0.overlaps(silenced) }
        pieces.removeFirst(count)
        let suspect = pieces.prefix { $0.endedAt <= surveyedAt }.count
        pieces.removeFirst(suspect)
        heldSamples = pieces.reduce(0) { $0 + $1.samples.count }
        return released
    }

    mutating func drop(capturedBefore date: Date) {
        pieces.removeAll { $0.startedAt < date }
        heldSamples = pieces.reduce(0) { $0 + $1.samples.count }
        keptFrom = max(keptFrom, date)
    }

    mutating func drop(overlapping silenced: [ClosedRange<Date>]) {
        pieces.removeAll { $0.overlaps(silenced) }
        heldSamples = pieces.reduce(0) { $0 + $1.samples.count }
    }

    mutating func dropAll() {
        pieces = []
        heldSamples = 0
    }
}

extension AudioSamples {
    var endedAt: Date {
        startedAt.addingTimeInterval(
            Double(samples.count) / Double(AudioChunk.transcriptionSampleRate)
        )
    }

    func overlaps(_ ranges: [ClosedRange<Date>]) -> Bool {
        ranges.contains { $0.lowerBound < endedAt && startedAt <= $0.upperBound }
    }
}
