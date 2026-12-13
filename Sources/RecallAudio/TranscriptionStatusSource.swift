import Foundation
import RecallCore
import RecallStorage

public actor TranscriptionStatusSource: CaptureSource {
    public nonisolated let name = "Transcription"

    static let pendingCountLimit = 1_000
    static let pendingCountLifetime: TimeInterval = 30

    private let work: @Sendable () async -> String
    private let skipped: @Sendable () async -> Set<Int64>
    private let database: RecallDatabase
    private let now: @Sendable () -> Date
    private var pendingCount: (count: Int, retried: Int, countedAt: Date)?

    public init(handler: TranscribingChunkHandler, database: RecallDatabase) {
        self.init(
            work: { [pipeline = handler.pipeline] in await pipeline.statusLine() },
            skipped: { [pipeline = handler.pipeline] in await pipeline.skippedSegments() },
            database: database,
            now: { Date() }
        )
    }

    init(
        work: @escaping @Sendable () async -> String,
        skipped: @escaping @Sendable () async -> Set<Int64> = { [] },
        database: RecallDatabase,
        now: @escaping @Sendable () -> Date
    ) {
        self.work = work
        self.skipped = skipped
        self.database = database
        self.now = now
    }

    public func start() async throws {}
    public func stop() async {}
    public func apply(_ state: RecordingState) async {}

    public func statusLine() async -> String {
        let work = await work()
        guard let pending = await pendingClips() else { return work }
        let limited = pending.count == Self.pendingCountLimit
        var line = "\(work), \(pending.count)\(limited ? "+" : "") clips pending"
        if pending.retried > 0 {
            line += ", \(pending.retried) to try again at the next launch"
        }
        return line
    }

    private func pendingClips() async -> (count: Int, retried: Int)? {
        let time = now()
        if let pendingCount,
            abs(time.timeIntervalSince(pendingCount.countedAt)) < Self.pendingCountLifetime
        {
            return (pendingCount.count, pendingCount.retried)
        }
        let skipped = await skipped()
        guard
            let ids = try? database.transcripts.pendingAudioSegments(
                limit: Self.pendingCountLimit + skipped.count
            ).compactMap(\.id)
        else { return nil }
        let retried = ids.filter { skipped.contains($0) }.count
        let count = min(ids.count - retried, Self.pendingCountLimit)
        pendingCount = (count, retried, time)
        return (count, retried)
    }
}
