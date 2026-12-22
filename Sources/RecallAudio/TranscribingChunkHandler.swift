import Foundation
import RecallStorage

public struct TranscribingChunkHandler: AudioChunkHandler {
    public let pipeline: TranscriptionPipeline

    public init(context: CaptureContext) {
        pipeline = TranscriptionPipeline(context: context)
    }

    public func handle(_ chunk: AudioChunk) async throws {
        try await pipeline.handle(chunk)
    }

    public func finishStretches() async {
        await pipeline.finishStretches()
    }

    public func retryModel(whileRecording: Bool) {
        pipeline.retryModel(whileRecording: whileRecording)
    }

    public func discardBuffered() async {
        await pipeline.discardBuffered()
    }

    public func discardWaiting(_ speech: PausedSpeech) async -> [AudioSegment] {
        await pipeline.discardWaiting(speech)
    }
}
