import Foundation
import RecallCore

public struct AudioChunker: Sendable {
    public let stream: AudioStream
    public let rules: ChunkingRules
    private var detector: any VoiceActivityDetector
    private let sampleRate = Double(AudioChunk.transcriptionSampleRate)
    static let gapTolerance: TimeInterval = 1

    var gates: AudioGateCounts?

    mutating func enableGateCounts() {
        guard stream == .mic, let energy = detector as? EnergyVoiceDetector else { return }
        gates = AudioGateCounts(quietest: energy.quietest)
    }

    private var leftover: [Float] = []
    private var leftoverStart = Date.distantPast
    private var open: OpenChunk?
    private var preRoll: [Float] = []
    private var preRollStart = Date.distantPast

    private struct OpenChunk {
        var startedAt: Date
        var samples: [Float] = []
        var quietFramesAtEnd = 0
        var speechSamples = 0
        var loudestFrame: Float = -120
    }

    public init(
        stream: AudioStream,
        rules: ChunkingRules = .standard,
        detector: any VoiceActivityDetector = EnergyVoiceDetector()
    ) {
        self.stream = stream
        self.rules = rules
        self.detector = detector
    }

    public var isHoldingAudio: Bool {
        open != nil || !leftover.isEmpty
    }

    public mutating func append(_ samples: [Float], startingAt date: Date) -> [AudioChunk] {
        appendSlice(samples[...], startingAt: date)
    }

    mutating func appendSlice(_ samples: ArraySlice<Float>, startingAt date: Date) -> [AudioChunk] {
        var finished: [AudioChunk] = []
        let expected = leftoverStart.addingTimeInterval(Double(leftover.count) / sampleRate)
        if isHoldingAudio || !preRoll.isEmpty,
            date.timeIntervalSince(expected) > Self.gapTolerance
        {
            finished += [finish()].compactMap { $0 }
        }
        if leftover.isEmpty {
            leftoverStart = date
        }
        leftover.append(contentsOf: samples)
        let frameSize = sampleCount(for: rules.frameLength)
        var used = 0
        while leftover.count - used >= frameSize {
            let frame = Array(leftover[used..<used + frameSize])
            let frameDate = leftoverStart.addingTimeInterval(Double(used) / sampleRate)
            if let chunk = take(frame, at: frameDate) {
                finished.append(chunk)
            }
            used += frameSize
        }
        leftover.removeFirst(used)
        leftoverStart = leftoverStart.addingTimeInterval(Double(used) / sampleRate)
        return finished
    }

    public mutating func finish() -> AudioChunk? {
        defer { clear() }
        if !leftover.isEmpty, var chunk = open {
            chunk.samples.append(contentsOf: leftover)
            chunk.loudestFrame = max(chunk.loudestFrame, leftover.decibels)
            open = chunk
        }
        guard let open else { return nil }
        guard open.samples.count >= sampleCount(for: rules.shortestFinalChunk) else {
            gates?.tooShort += 1
            return nil
        }
        return keepUnlessSilent(open)
    }

    public mutating func discard() {
        if open != nil { gates?.discarded += 1 }
        clear()
    }

    private mutating func clear() {
        open = nil
        leftover = []
        preRoll = []
    }

    private mutating func take(_ frame: [Float], at date: Date) -> AudioChunk? {
        let speech = detector.isSpeech(frame)
        guard var chunk = open ?? opened(at: date, speech: speech) else {
            gates?.frame(level: frame.decibels, speech: speech)
            holdForPreRoll(frame, at: date)
            return nil
        }
        open = nil
        chunk.samples.append(contentsOf: frame)
        let level = frame.decibels
        gates?.frame(level: level, speech: speech)
        chunk.loudestFrame = max(chunk.loudestFrame, level)
        chunk.quietFramesAtEnd = speech ? 0 : chunk.quietFramesAtEnd + 1
        chunk.speechSamples += speech ? frame.count : 0

        let length = chunk.samples.count
        let quiet = chunk.quietFramesAtEnd * frame.count
        let atPause =
            quiet >= sampleCount(for: rules.pauseLength)
            && length >= sampleCount(for: rules.earliestCut)
        let ended = rules.gatesOnSpeech && quiet >= sampleCount(for: rules.quietToClose)
        guard atPause || ended || length >= sampleCount(for: rules.maximumLength) else {
            open = chunk
            return nil
        }
        open = nil
        return keepUnlessSilent(chunk)
    }

    private mutating func opened(at date: Date, speech: Bool) -> OpenChunk? {
        guard speech || !rules.gatesOnSpeech else { return nil }
        gates?.opened += 1
        defer { preRoll = [] }
        guard !preRoll.isEmpty else { return OpenChunk(startedAt: date) }
        trimPreRoll(to: sampleCount(for: rules.preRoll))
        return OpenChunk(
            startedAt: preRollStart,
            samples: preRoll,
            loudestFrame: preRoll.decibels
        )
    }

    private mutating func holdForPreRoll(_ frame: [Float], at date: Date) {
        if preRoll.isEmpty {
            preRollStart = date
        }
        preRoll.append(contentsOf: frame)
        let limit = sampleCount(for: rules.preRoll)
        if preRoll.count >= 2 * max(limit, frame.count) {
            trimPreRoll(to: limit)
        }
    }

    private mutating func trimPreRoll(to limit: Int) {
        let extra = preRoll.count - limit
        guard extra > 0 else { return }
        preRoll.removeFirst(extra)
        preRollStart = preRollStart.addingTimeInterval(Double(extra) / sampleRate)
    }

    private mutating func keepUnlessSilent(_ chunk: OpenChunk) -> AudioChunk? {
        if let gate = rules.silenceGate, chunk.loudestFrame < gate {
            gates?.silent += 1
            return nil
        }
        if rules.gatesOnSpeech, chunk.speechSamples < sampleCount(for: rules.leastSpeech) {
            gates?.insufficientSpeech += 1
            return nil
        }
        gates?.emitted += 1
        return AudioChunk(stream: stream, startedAt: chunk.startedAt, samples: chunk.samples)
    }

    private func sampleCount(for seconds: TimeInterval) -> Int {
        Int((seconds * sampleRate).rounded())
    }
}
