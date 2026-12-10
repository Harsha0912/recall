import Foundation
import RecallCore
import RecallStorage

public actor TranscriptionStatusSource: CaptureSource {
    public nonisolated let name = "Transcription"

    static let pendingCountLimit = 1_000
    static let pendingCountLifetime: TimeInterval = 30

    private let work: @Sendable () async -> String
    private let database: RecallDatabase
    private let now: @Sendable () -> Date
    private var pendingCount: (count: Int, countedAt: Date)?

    public init(handler: TranscribingChunkHandler, database: RecallDatabase) {
        self.init(
            work: { [pipeline = handler.pipeline] in await pipeline.statusLine() },
            database: database,
            now: { Date() }
        )
    }

    init(
        work: @escaping @Sendable () async -> String,
        database: RecallDatabase,
        now: @escaping @Sendable () -> Date
    ) {
        self.work = work
        self.database = database
        self.now = now
    }

    public func start() async throws {}
    public func stop() async {}
    public func apply(_ state: RecordingState) async {}

    public func statusLine() async -> String {
        let work = await work()
        guard let pending = pendingClips() else { return work }
        let count = pending == Self.pendingCountLimit ? "\(pending)+" : "\(pending)"
        return "\(work), \(count) clips pending"
    }

    private func pendingClips() -> Int? {
        let time = now()
        if let pendingCount,
            abs(time.timeIntervalSince(pendingCount.countedAt)) < Self.pendingCountLifetime
        {
            return pendingCount.count
        }
        guard
            let count = try? database.transcripts.pendingAudioSegments(
                limit: Self.pendingCountLimit
            ).count
        else { return nil }
        pendingCount = (count, time)
        return count
    }
}
