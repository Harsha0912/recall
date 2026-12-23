import Foundation
import RecallCore
import RecallStorage

public struct AudioChunk: Equatable, Sendable {
    public static let transcriptionSampleRate = 16_000

    public var stream: AudioStream
    public var startedAt: Date
    public var samples: [Float]
    public var sampleRate: Int
    public var audioSegment: AudioSegment?
    public var audioSegmentID: Int64? { audioSegment?.id }
    var startsNewStretch = false
    var skipsSpeechCheck = false

    public init(
        stream: AudioStream,
        startedAt: Date,
        samples: [Float],
        sampleRate: Int = AudioChunk.transcriptionSampleRate,
        audioSegment: AudioSegment? = nil
    ) {
        self.stream = stream
        self.startedAt = startedAt
        self.samples = samples
        self.sampleRate = sampleRate
        self.audioSegment = audioSegment
    }

    public var duration: TimeInterval {
        sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0
    }

    public var endedAt: Date {
        startedAt.addingTimeInterval(duration)
    }

    var range: ClosedRange<Date> { startedAt...max(startedAt, endedAt) }
}

public protocol AudioChunkHandler: Sendable {
    func handle(_ chunk: AudioChunk) async throws

    func finishStretches() async

    func retryModel(whileRecording: Bool)

    func discardBuffered() async

    func takeWaiting(_ clips: [AudioSegment]) -> [AudioSegment]

    func takeWaiting(files: [String]) -> [String]

    func takeAllButKept(_ clips: [AudioSegment]) -> [AudioSegment]

    func discardWaiting(_ speech: PausedSpeech) async -> [AudioSegment]
}

extension AudioChunkHandler {
    public func finishStretches() async {}
    public func retryModel(whileRecording: Bool) {}
    public func discardBuffered() async {}
    public func takeWaiting(_ clips: [AudioSegment]) -> [AudioSegment] { [] }
    public func takeWaiting(files: [String]) -> [String] { files }
    public func takeAllButKept(_ clips: [AudioSegment]) -> [AudioSegment] { clips }
    public func discardWaiting(_ speech: PausedSpeech) async -> [AudioSegment] { [] }
}
