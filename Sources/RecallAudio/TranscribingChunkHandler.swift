import Foundation
import RecallStorage

/// Turns each audio chunk into saved transcript segments with speaker labels.
///
/// NOT BUILT YET: it drops every chunk. The transcription work fills it in
/// here and keeps `init(context:)`. When built it should pick the engine with
/// `chooseEngineTier` (or `context.tier`), call `TranscriptionEngine` and
/// `Diarizer`, redact the text with `Redactor`, and save `TranscriptRecord`s
/// with absolute times through `context.database.transcripts`.
public struct TranscribingChunkHandler: AudioChunkHandler {
    private let context: CaptureContext

    public init(context: CaptureContext) {
        self.context = context
    }

    public func handle(_ chunk: AudioChunk) async throws {}
}
