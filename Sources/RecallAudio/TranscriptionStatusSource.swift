import RecallCore
import RecallStorage

public actor TranscriptionStatusSource: CaptureSource {
    public nonisolated let name = "Transcription"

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
