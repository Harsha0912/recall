import Foundation
import RecallCore

public struct AudioChunker: Sendable {
    public let stream: AudioStream
    public let rules: ChunkingRules
    public let replayCut: ReplayCutRules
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
    private var replayCutSamplesLeft: Int?
    private var samplesSinceReplayCut: Int?
    private var pauseMark: PauseMark?
    private var lostSpeech: [(from: Date, to: Date)] = []
    private var replayCutMark: PauseMark?

    private struct OpenChunk {
        var startedAt: Date
        var samples: [Float] = []
        var quietFramesAtEnd = 0
        var speechSamples = 0
        var loudestFrame: Float = -120
        var samplesBefore = 0
        var continuesSpeech: Bool { samplesBefore > 0 }
    }

    private struct PauseMark {
        var position: Int
        var speechSamples: Int
        var loudestFrame: Float
    }

    public init(
        stream: AudioStream,
        rules: ChunkingRules = .standard,
        replayCut: ReplayCutRules = .standard,
        detector: any VoiceActivityDetector = EnergyVoiceDetector()
    ) {
        self.stream = stream
        self.rules = rules
        self.replayCut = replayCut
        self.detector = detector
    }

    @discardableResult
    mutating func cutAtNextPause(heardBy cutoff: Date = .distantFuture) -> Bool {
        guard let open, !open.continuesSpeech, open.startedAt <= cutoff,
            samplesSinceReplayCut == nil
        else { return false }
        if replayCutSamplesLeft == nil {
            replayCutSamplesLeft = sampleCount(for: replayCut.waitLimit)
            replayCutMark = pauseMark
        }
        return true
    }

    var replayCutHead: ArraySlice<Float>? {
        guard replayCutSamplesLeft != nil, let open, let mark = replayCutMark,
            open.samples.count - mark.position >= followOnSamples, keepsHead(mark, of: open)
        else { return nil }
        return open.samples[..<mark.position]
    }

    mutating func cutForReplay() -> AudioChunk? {
        guard replayCutHead != nil, let chunk = open, let mark = replayCutMark else { return nil }
        skipReplayCut()
        pauseMark = nil
        open = OpenChunk(
            startedAt: chunk.startedAt.addingTimeInterval(Double(mark.position) / sampleRate),
            samples: Array(chunk.samples[mark.position...]),
            quietFramesAtEnd: chunk.quietFramesAtEnd,
            speechSamples: chunk.speechSamples - mark.speechSamples,
            loudestFrame: chunk.loudestFrame,
            samplesBefore: mark.position
        )
        gates?.emitted += 1
        gates?.opened += 1
        return AudioChunk(
            stream: stream,
            startedAt: chunk.startedAt,
            samples: Array(chunk.samples[..<mark.position])
        )
    }

    mutating func skipReplayCut() {
        replayCutSamplesLeft = nil
        replayCutMark = nil
        samplesSinceReplayCut = 0
    }

    public var isHoldingAudio: Bool {
        open != nil || !leftover.isEmpty
    }

    var heldSamples: Int {
        (open?.samples.count ?? 0) + leftover.count + preRoll.count
    }

    var holdsTooLittleSpeech: Bool {
        guard let open, open.speechSamples > 0 else { return false }
        return open.samples.count + leftover.count < sampleCount(for: rules.shortestFinalChunk)
    }

    mutating func takeLostSpeech() -> [(from: Date, to: Date)] {
        defer { lostSpeech = [] }
        return lostSpeech
    }

    private mutating func lose(_ chunk: OpenChunk) {
        guard chunk.speechSamples >= sampleCount(for: rules.leastSpeech) else { return }
        let seconds = Double(chunk.samples.count) / sampleRate
        lostSpeech.append((chunk.startedAt, chunk.startedAt.addingTimeInterval(seconds)))
    }

    var openSpeech: AudioChunk? {
        guard let open, open.speechSamples > 0 else { return nil }
        return AudioChunk(
            stream: stream,
            startedAt: open.startedAt,
            samples: open.samples + leftover
        )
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
            let frameDate = leftoverStart.addingTimeInterval(Double(used) / sampleRate)
            if let chunk = take(leftover[used..<used + frameSize], at: frameDate) {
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
            lose(open)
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
        replayCutSamplesLeft = nil
        replayCutMark = nil
        pauseMark = nil
    }

    private mutating func take(_ frame: ArraySlice<Float>, at date: Date) -> AudioChunk? {
        let level = frame.decibels
        let speech = detector.isSpeech(frame, decibels: level)
        if let since = samplesSinceReplayCut {
            let heard = since + frame.count
            samplesSinceReplayCut = heard < sampleCount(for: replayCut.spacing) ? heard : nil
        }
        guard var chunk = open ?? opened(at: date, speech: speech) else {
            gates?.frame(level: level, speech: speech)
            holdForPreRoll(frame, at: date)
            return nil
        }
        open = nil
        chunk.samples.append(contentsOf: frame)
        gates?.frame(level: level, speech: speech)
        chunk.loudestFrame = max(chunk.loudestFrame, level)
        chunk.quietFramesAtEnd = speech ? 0 : chunk.quietFramesAtEnd + 1
        chunk.speechSamples += speech ? frame.count : 0

        let length = chunk.samplesBefore + chunk.samples.count
        let quiet = chunk.quietFramesAtEnd * frame.count
        let atPause =
            quiet >= sampleCount(for: rules.pauseLength)
            && length >= sampleCount(for: rules.earliestCut)
        let ended = rules.gatesOnSpeech && quiet >= sampleCount(for: rules.quietToClose)
        guard atPause || ended || length >= sampleCount(for: rules.maximumLength) else {
            notePause(in: chunk, quiet: quiet, frame: frame.count)
            open = chunk
            return nil
        }
        open = nil
        replayCutSamplesLeft = nil
        replayCutMark = nil
        pauseMark = nil
        return keepUnlessSilent(chunk)
    }

    private mutating func notePause(in chunk: OpenChunk, quiet: Int, frame: Int) {
        let pause = sampleCount(for: replayCut.pauseLength)
        if quiet == 0 {
            pauseMark = nil
        } else if quiet >= pause, quiet - frame < pause {
            let mark = PauseMark(
                position: chunk.samples.count,
                speechSamples: chunk.speechSamples,
                loudestFrame: chunk.loudestFrame
            )
            pauseMark = mark
            let waits = replayCutSamplesLeft != nil
            if waits, replayCutMark.map({ !keepsHead($0, of: chunk) }) ?? true {
                replayCutMark = mark
            }
        }
        guard let left = replayCutSamplesLeft, left <= frame else {
            replayCutSamplesLeft = replayCutSamplesLeft.map { $0 - frame }
            return
        }
        replayCutSamplesLeft = nil
        replayCutMark = nil
    }

    private func keepsHead(_ mark: PauseMark, of chunk: OpenChunk) -> Bool {
        guard mark.position >= sampleCount(for: replayCut.shortestChunk) else { return false }
        if let gate = rules.silenceGate, mark.loudestFrame < gate { return false }
        return !rules.gatesOnSpeech || mark.speechSamples >= sampleCount(for: rules.leastSpeech)
    }

    private var followOnSamples: Int {
        sampleCount(for: max(replayCut.followOnLength, rules.shortestFinalChunk))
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

    private mutating func holdForPreRoll(_ frame: ArraySlice<Float>, at date: Date) {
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
        if !chunk.continuesSpeech {
            if let gate = rules.silenceGate, chunk.loudestFrame < gate {
                gates?.silent += 1
                lose(chunk)
                return nil
            }
            if rules.gatesOnSpeech, chunk.speechSamples < sampleCount(for: rules.leastSpeech) {
                gates?.insufficientSpeech += 1
                return nil
            }
        }
        gates?.emitted += 1
        var kept = AudioChunk(stream: stream, startedAt: chunk.startedAt, samples: chunk.samples)
        kept.skipsSpeechCheck = chunk.continuesSpeech
        return kept
    }

    private func sampleCount(for seconds: TimeInterval) -> Int {
        Int((seconds * sampleRate).rounded())
    }
}
