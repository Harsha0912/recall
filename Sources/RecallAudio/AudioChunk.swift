import Foundation
import RecallCore

/// A finished piece of recorded audio, handed from the recorder to
/// transcription. Chunks are a few seconds to a minute long.
public struct AudioChunk: Equatable, Sendable {
    /// The sample rate transcription and speaker labels expect. The recorder
    /// converts to this before it makes a chunk.
    public static let transcriptionSampleRate = 16_000

    public var stream: AudioStream
    /// Wall-clock time of the first sample.
    public var startedAt: Date
    /// Mono samples in -1...1.
    public var samples: [Float]
    public var sampleRate: Int
    /// The saved encrypted audio file this chunk belongs to, if it has one
    /// yet, so transcripts can point at it.
    public var audioSegmentID: Int64?

    public init(
        stream: AudioStream,
        startedAt: Date,
        samples: [Float],
        sampleRate: Int = AudioChunk.transcriptionSampleRate,
        audioSegmentID: Int64? = nil
    ) {
        self.stream = stream
        self.startedAt = startedAt
        self.samples = samples
        self.sampleRate = sampleRate
        self.audioSegmentID = audioSegmentID
    }

    /// Length in seconds.
    public var duration: TimeInterval {
        sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0
    }

    /// When the chunk ends, in wall-clock time.
    public var endedAt: Date {
        startedAt.addingTimeInterval(duration)
    }
}

/// Gets every finished chunk from `AudioRecorder`, in order per stream.
///
/// The transcription work implements this (see `TranscribingChunkHandler`).
/// Tests implement it with a fake that only collects chunks.
public protocol AudioChunkHandler: Sendable {
    /// Called once per chunk. A slow handler must not block recording, so
    /// the recorder calls this from its own task, never from the audio thread.
    func handle(_ chunk: AudioChunk) async throws

    /// Recording stopped, paused or call mode turned off: finish any work
    /// that waits for the end of a stretch of audio, such as speaker labels.
    func finishStretches() async

    /// Drops every chunk still waiting and any audio held for later.
    /// "Delete the last N minutes" calls it through `AudioRecorder`.
    func discardBuffered() async

    /// Drops the chunks still waiting to be transcribed, in memory or left
    /// on disk for later, and returns their audio segment IDs. Pause calls
    /// it, then deletes those clips, so they are never transcribed. The
    /// chunk being transcribed right now finishes and is not returned.
    func discardWaiting() async -> [Int64]
}

extension AudioChunkHandler {
    public func finishStretches() async {}
    public func discardBuffered() async {}
    public func discardWaiting() async -> [Int64] { [] }
}
