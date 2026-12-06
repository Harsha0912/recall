import Foundation

struct DropStretch: Equatable, Sendable {
    var range: ClosedRange<Date>
    var reason: AudioDrop
}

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

    mutating func hold(_ piece: AudioSamples) -> [AudioDrop: TimeInterval] {
        guard !piece.samples.isEmpty else { return [:] }
        guard piece.startedAt >= keptFrom else { return [.settling: piece.seconds] }
        pieces.append(piece)
        heldSamples += piece.samples.count
        var trimmed: TimeInterval = 0
        while heldSamples > Self.mostSamples, !pieces.isEmpty {
            let oldest = pieces.removeFirst()
            heldSamples -= oldest.samples.count
            trimmed += oldest.seconds
        }
        return trimmed > 0 ? [.holdFull: trimmed] : [:]
    }

    mutating func release(
        surveyedAt: Date,
        suspectFrom: Date? = nil,
        dropping silenced: [DropStretch] = []
    ) -> (released: [AudioSamples], dropped: [AudioDrop: TimeInterval]) {
        let cleared = min(surveyedAt, suspectFrom ?? surveyedAt)
        let count = pieces.prefix { $0.endedAt <= cleared }.count
        var dropped: [AudioDrop: TimeInterval] = [:]
        var released: [AudioSamples] = []
        for piece in pieces.prefix(count) {
            if let reason = piece.firstOverlap(silenced) {
                dropped[reason, default: 0] += piece.seconds
            } else {
                released.append(piece)
            }
        }
        pieces.removeFirst(count)
        let suspect = pieces.prefix { $0.endedAt <= surveyedAt }
        let suspectSeconds = suspect.reduce(0) { $0 + $1.seconds }
        if suspectSeconds > 0 { dropped[.windowEvent, default: 0] += suspectSeconds }
        pieces.removeFirst(suspect.count)
        heldSamples = pieces.reduce(0) { $0 + $1.samples.count }
        return (released, dropped)
    }

    mutating func drop(capturedBefore date: Date) -> TimeInterval {
        let gone = pieces.filter { $0.startedAt < date }.reduce(0) { $0 + $1.seconds }
        pieces.removeAll { $0.startedAt < date }
        heldSamples = pieces.reduce(0) { $0 + $1.samples.count }
        keptFrom = max(keptFrom, date)
        return gone
    }

    mutating func drop(overlapping silenced: [DropStretch]) -> [AudioDrop: TimeInterval] {
        var dropped: [AudioDrop: TimeInterval] = [:]
        pieces.removeAll { piece in
            guard let reason = piece.firstOverlap(silenced) else { return false }
            dropped[reason, default: 0] += piece.seconds
            return true
        }
        heldSamples = pieces.reduce(0) { $0 + $1.samples.count }
        return dropped
    }

    mutating func dropAll() -> TimeInterval {
        defer {
            pieces = []
            heldSamples = 0
        }
        return heldSeconds
    }
}

extension AudioSamples {
    var seconds: TimeInterval {
        Double(samples.count) / Double(AudioChunk.transcriptionSampleRate)
    }

    var endedAt: Date {
        startedAt.addingTimeInterval(seconds)
    }

    func overlaps(_ ranges: [ClosedRange<Date>]) -> Bool {
        ranges.contains { $0.lowerBound < endedAt && startedAt <= $0.upperBound }
    }

    func firstOverlap(_ stretches: [DropStretch]) -> AudioDrop? {
        stretches.first { overlaps([$0.range]) }?.reason
    }
}
