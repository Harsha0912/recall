import RecallCore
import RecallStorage

/// The "Transcription" line in the menu and in `recall status`, such as
/// "12 chunks transcribed, 1 empty with sound, 2 clips pending".
///
/// It records nothing. It is a `CaptureSource` only so `LiveSources` lists
/// it next to the recorders; the transcription work itself runs inside
/// `AudioRecorder`'s chunk handler.
public actor TranscriptionStatusSource: CaptureSource {
    public nonisolated let name = "Transcription"

    /// Counting stops here, so a big backlog never makes the status slow.
    static let pendingCountLimit = 1_000

    private let handler: TranscribingChunkHandler
    private let database: RecallDatabase

    public init(handler: TranscribingChunkHandler, database: RecallDatabase) {
        self.handler = handler
        self.database = database
    }

    public func start() async throws {}
    public func stop() async {}
    public func apply(_ state: RecordingState) async {}

    public func statusLine() async -> String {
        let work = await handler.pipeline.statusLine()
        guard
            let pending = try? database.transcripts.pendingAudioSegments(
                limit: Self.pendingCountLimit
            ).count
        else { return work }
        let count = pending == Self.pendingCountLimit ? "\(pending)+" : "\(pending)"
        return "\(work), \(count) clips pending"
    }
}
