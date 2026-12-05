import Foundation
import RecallCore

public struct AudioChunker: Sendable {
    public let stream: AudioStream
    public let rules: ChunkingRules
    private var detector: any VoiceActivityDetector
    private let sampleRate = Double(AudioChunk.transcriptionSampleRate)
    static let gapTolerance: TimeInterval = 1

    private var leftover: [Float] = []
    private var leftoverStart = Date.distantPast
    private var open: OpenChunk?

    private struct OpenChunk {
        var startedAt: Date
        var samples: [Float] = []
        var quietFramesAtEnd = 0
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
        var finished: [AudioChunk] = []
        let expected = leftoverStart.addingTimeInterval(Double(leftover.count) / sampleRate)
        if isHoldingAudio, date.timeIntervalSince(expected) > Self.gapTolerance {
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
        defer { discard() }
        if !leftover.isEmpty {
            var chunk = open ?? OpenChunk(startedAt: leftoverStart)
            chunk.samples.append(contentsOf: leftover)
            chunk.loudestFrame = max(chunk.loudestFrame, leftover.decibels)
            open = chunk
        }
        guard let open, open.samples.count >= sampleCount(for: rules.shortestFinalChunk) else {
            return nil
        }
        return keepUnlessSilent(open)
    }

    public mutating func discard() {
        open = nil
        leftover = []
    }

    private mutating func take(_ frame: [Float], at date: Date) -> AudioChunk? {
        var chunk = open ?? OpenChunk(startedAt: date)
        open = nil
        chunk.samples.append(contentsOf: frame)
        chunk.loudestFrame = max(chunk.loudestFrame, frame.decibels)
        chunk.quietFramesAtEnd = detector.isSpeech(frame) ? 0 : chunk.quietFramesAtEnd + 1

        let length = chunk.samples.count
        let pause = chunk.quietFramesAtEnd * frame.count >= sampleCount(for: rules.pauseLength)
        let atPause = pause && length >= sampleCount(for: rules.earliestCut)
        guard atPause || length >= sampleCount(for: rules.maximumLength) else {
            open = chunk
            return nil
        }
        open = nil
        return keepUnlessSilent(chunk)
    }

    private func keepUnlessSilent(_ chunk: OpenChunk) -> AudioChunk? {
        if let gate = rules.silenceGate, chunk.loudestFrame < gate {
            return nil
        }
        return AudioChunk(stream: stream, startedAt: chunk.startedAt, samples: chunk.samples)
    }

    private func sampleCount(for seconds: TimeInterval) -> Int {
        Int((seconds * sampleRate).rounded())
    }
}
