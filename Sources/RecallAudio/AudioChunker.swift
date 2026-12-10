import Foundation
import RecallCore

/// Cuts one stream of 16 kHz mono audio into back-to-back chunks of about
/// 30 seconds.
///
/// Feed it audio with `append`, in order. It hands back each chunk as soon
/// as the chunk ends. Every sample lands in exactly one chunk; the only
/// audio it ever drops is a whole chunk that is plainly silent (see
/// `ChunkingRules.silenceGate`). `finish()` returns the chunk still open
/// (when recording stops), and `discard()` drops it (on pause or delete).
/// It is a plain value with no threads or files, so tests drive it with
/// generated samples.
public struct AudioChunker: Sendable {
    public let stream: AudioStream
    public let rules: ChunkingRules
    /// Finds pauses to cut at. It never decides what audio is kept.
    private var detector: any VoiceActivityDetector
    private let sampleRate = Double(AudioChunk.transcriptionSampleRate)

    /// Samples that do not make a whole frame yet, and when the first one played.
    private var leftover: [Float] = []
    private var leftoverStart = Date.distantPast
    private var open: OpenChunk?

    /// A chunk that has started but not ended yet.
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

    /// True while some audio is held in memory and not yet in a chunk.
    public var isHoldingAudio: Bool {
        open != nil || !leftover.isEmpty
    }

    /// Adds samples that start playing at `date`. Returns the chunks that
    /// ended inside them, usually none.
    public mutating func append(_ samples: [Float], startingAt date: Date) -> [AudioChunk] {
        if leftover.isEmpty {
            leftoverStart = date
        }
        leftover.append(contentsOf: samples)
        let frameSize = sampleCount(for: rules.frameLength)
        var finished: [AudioChunk] = []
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

    /// Ends the open chunk and returns it, unless it is plainly silent or
    /// shorter than `ChunkingRules.shortestFinalChunk`. The last few samples
    /// that do not make a whole frame go in it too.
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

    /// Forgets every sample held in memory.
    public mutating func discard() {
        open = nil
        leftover = []
    }

    /// Adds one frame and returns a chunk if this frame ended one.
    private mutating func take(_ frame: [Float], at date: Date) -> AudioChunk? {
        var chunk = open ?? OpenChunk(startedAt: date)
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
