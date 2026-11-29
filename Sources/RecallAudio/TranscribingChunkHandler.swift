import Foundation
import RecallStorage

/// The chunk handler `AudioRecorder` uses unless a test passes another one.
///
/// It hands every chunk to a `TranscriptionPipeline` built for the context:
/// the Parakeet engine for the context's tier, FluidAudio speaker labels,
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
}
