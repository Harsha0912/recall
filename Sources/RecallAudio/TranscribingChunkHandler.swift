import Foundation
import RecallStorage

public struct TranscribingChunkHandler: AudioChunkHandler, HearsUnsavedSpeech {
    public let pipeline: TranscriptionPipeline

    public init(context: CaptureContext) {
        pipeline = TranscriptionPipeline(context: context)
    }

    func listen(to recorders: [StreamRecorder]) {
        pipeline.listen(to: recorders)
    }

    public func handle(_ chunk: AudioChunk) async throws {
        try await pipeline.handle(chunk)
    }

    public func finishStretches() async {
        await pipeline.finishStretches()
    }

    public func discardBuffered() async {
        await pipeline.discardBuffered()
    }

    public func discardWaiting() async -> Set<AudioSegment.Identity> {
        await pipeline.discardWaiting()
    }
}
