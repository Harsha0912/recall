import Foundation
import RecallStorage

/// The chunk handler `AudioRecorder` uses unless a test passes another one.
///
/// It hands every chunk to a `TranscriptionPipeline` built for the context:
/// the speech engine for the context's tier, FluidAudio speaker labels,
/// redaction, and saving through `context.database.transcripts`. Building it
/// loads nothing; the models load when the first chunk arrives.
public struct TranscribingChunkHandler: AudioChunkHandler {
    public let pipeline: TranscriptionPipeline

    public init(context: CaptureContext) {
        pipeline = TranscriptionPipeline(context: context)
    }

    public func handle(_ chunk: AudioChunk) async throws {
        try await pipeline.handle(chunk)
    }

    /// `AudioRecorder` calls this when it stops, pauses or call mode turns
    /// off, so the last stretch of speech gets the more accurate offline
    /// speaker labels.
    public func finishStretches() async {
        await pipeline.finishStretches()
    }

    public func discardBuffered() async {
        await pipeline.discardBuffered()
    }

    public func discardWaiting() async -> [Int64] {
        await pipeline.discardWaiting()
    }
}
