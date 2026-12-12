import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage

public actor EmbeddingIndexer: CaptureSource {
    public nonisolated let name = "Meaning index"

    public static let settleDelay: TimeInterval = 60

    private let database: RecallDatabase
    private let engine: (any EmbeddingEngine)?
    private let unavailableReason: String
    private let battery: BatteryCheck
    private let batchSize: Int
    private let idleSleep: Duration
    private let modelRetry: Duration
    private var task: Task<Void, Never>?
    private var lastLine = "starting"
    private var faultWait: Duration
    private var watermark: PendingWatermark?
    private let sleep: @Sendable (Duration) async -> Void
    private let now: @Sendable () -> Date

    public init(
        database: RecallDatabase,
        engine: (any EmbeddingEngine)?,
        unavailableReason: String = "no embedding engine",
        battery: BatteryCheck = .live,
        batchSize: Int = 16,
        idleSleep: Duration = .seconds(30),
        modelRetry: Duration = .seconds(60),
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.sleep = sleep
        self.now = now
        self.modelRetry = modelRetry
        self.database = database
        self.engine = engine
        self.unavailableReason = unavailableReason
        self.battery = battery
        self.batchSize = batchSize
        self.idleSleep = idleSleep
        faultWait = idleSleep
    }

    public static func live(context: CaptureContext) -> EmbeddingIndexer {
        let meaning = MeaningSetup(tier: context.tier)
        return EmbeddingIndexer(
            database: context.database,
            engine: meaning.engine(),
            unavailableReason: meaning.unavailableReason
        )
    }

    public func start() async throws {
        guard let engine else {
            lastLine = "off: \(unavailableReason)"
            return
        }
        await endLoop()
        task = Task(priority: .background) { await self.runLoop(engine: engine) }
    }

    public func stop() async {
        await endLoop()
        guard task == nil else { return }
        await engine?.stop()
        lastLine = "stopped"
    }

    private func endLoop() async {
        guard let running = task else { return }
        task = nil
        running.cancel()
        await engine?.stop()
        await running.value
    }

    public func apply(_ state: RecordingState) async {}

    public func statusLine() async -> String {
        lastLine
    }

    public static let attemptsPerRow = 3
    public static let faultStreak = 3
    public static let probeText = "Recall checks that the embedding model answers."

    @discardableResult
    public func indexAll(now: @Sendable () -> Date = Date.init) async throws -> Int {
        guard let engine else { throw SearchError.meaningUnavailable(unavailableReason) }
        try await engine.prepare()
        try database.embeddings.deleteVectors(notFrom: engine.modelID)
        var embedded = 0
        while true {
            let round = try await indexRound(engine: engine, now: now())
            embedded += round.embedded
            if round.isEmpty {
                return embedded
            }
        }
    }

    private func runLoop(engine: any EmbeddingEngine) async {
        guard await loadModel(engine) else { return }
        while !Task.isCancelled {
            if battery.shouldWait {
                lastLine = "waiting: on battery below \(Int(BatteryCheck.threshold * 100))%"
                await sleep(idleSleep)
                continue
            }
            do {
                let mark = try database.embeddings.watermark(
                    model: engine.modelID,
                    from: watermark
                )
                watermark = mark
                let round = try await indexRound(engine: engine, now: now(), after: mark)
                lastLine = try statusText(engine: engine)
                if round.isEmpty {
                    await sleep(idleSleep)
                }
            } catch {
                lastLine = "error: \(error)"
                await sleep(faultWait)
                faultWait = min(faultWait * 2, .seconds(30 * 60))
                guard await loadModel(engine) else { return }
                continue
            }
            faultWait = idleSleep
        }
    }

    private func loadModel(_ engine: any EmbeddingEngine) async -> Bool {
        var wait = modelRetry
        while !Task.isCancelled {
            do {
                lastLine = "loading \(engine.modelID)"
                try await engine.prepare()
                try database.embeddings.deleteVectors(notFrom: engine.modelID)
                watermark = nil
                return true
            } catch {
                lastLine = "waiting for the model (\(error)), trying again in \(wait)"
                await sleep(wait)
                wait = min(wait * 2, .seconds(30 * 60))
            }
        }
        return false
    }

    private func indexRound(
        engine: any EmbeddingEngine,
        now: Date,
        after mark: PendingWatermark? = nil
    ) async throws -> IndexRound {
        let settled = now.addingTimeInterval(-Self.settleDelay)
        let store = database.embeddings
        let model = engine.modelID
        let moments = try await index(
            try store.pendingMoments(
                model: model,
                settledBefore: settled,
                limit: batchSize,
                after: mark?.momentRowID ?? 0
            ),
            engine: engine,
            chunks: { EmbeddingText.chunks(of: $0.moment, maxCharacters: engine.maxCharacters) },
            save: { try store.save($0, for: $1, model: model) },
            markFailed: { try store.markFailed($0, model: model) }
        )
        let transcripts = try await index(
            try store.pendingTranscripts(
                model: model,
                settledBefore: settled,
                limit: batchSize,
                after: mark?.transcriptID ?? 0
            ),
            engine: engine,
            chunks: { EmbeddingText.chunks(of: $0.record, maxCharacters: engine.maxCharacters) },
            save: { try store.save($0, for: $1, model: model) },
            markFailed: { try store.markFailed($0, model: model) }
        )
        return moments + transcripts
    }

    private func index<Pending>(
        _ rows: [Pending],
        engine: any EmbeddingEngine,
        chunks: (Pending) -> [String],
        save: ([[Float]], Pending) throws -> Bool,
        markFailed: (Pending) throws -> Bool
    ) async throws -> IndexRound {
        var round = IndexRound()
        var streak: [Pending] = []
        for row in rows {
            let pieces = chunks(row)
            guard !pieces.isEmpty else {
                round.failed += try markFailed(row) ? 1 : 0
                continue
            }
            guard let vectors = try await vectors(for: pieces, engine: engine) else {
                streak.append(row)
                if streak.count >= Self.faultStreak {
                    round += try await retryAfterRestart(
                        streak,
                        engine: engine,
                        chunks: chunks,
                        save: save,
                        markFailed: markFailed
                    )
                    streak = []
                }
                continue
            }
            for failed in streak {
                round.failed += try markFailed(failed) ? 1 : 0
            }
            streak = []
            round.embedded += try save(vectors, row) ? 1 : 0
        }
        if !streak.isEmpty {
            round += try await retryAfterRestart(
                streak,
                engine: engine,
                chunks: chunks,
                save: save,
                markFailed: markFailed
            )
        }
        return round
    }

    private func retryAfterRestart<Pending>(
        _ streak: [Pending],
        engine: any EmbeddingEngine,
        chunks: (Pending) -> [String],
        save: ([[Float]], Pending) throws -> Bool,
        markFailed: (Pending) throws -> Bool
    ) async throws -> IndexRound {
        await engine.stop()
        try await requireHealthy(engine, streak: streak.count)
        var round = IndexRound()
        for row in streak {
            let pieces = chunks(row)
            if let vectors = try await embedOnce(pieces, engine: engine) {
                round.embedded += try save(vectors, row) ? 1 : 0
                continue
            }
            try await requireHealthy(engine, streak: streak.count)
            round.failed += try markFailed(row) ? 1 : 0
        }
        return round
    }

    private func requireHealthy(_ engine: any EmbeddingEngine, streak: Int) async throws {
        guard try await embedOnce([Self.probeText], engine: engine) != nil else {
            await engine.stop()
            throw EmbeddingIndexerFault.manyRowsFailed(streak)
        }
    }

    private func embedOnce(_ chunks: [String], engine: any EmbeddingEngine) async throws
        -> [[Float]]?
    {
        try Task.checkCancellation()
        do {
            try await engine.prepare()
            let vectors = try await engine.embed(chunks, as: .document)
            return vectors.count == chunks.count ? vectors : nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private func vectors(for chunks: [String], engine: any EmbeddingEngine) async throws
        -> [[Float]]?
    {
        for _ in 0..<Self.attemptsPerRow {
            try Task.checkCancellation()
            try await engine.prepare()
            do {
                let vectors = try await engine.embed(chunks, as: .document)
                if vectors.count == chunks.count {
                    return vectors
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
        try Task.checkCancellation()
        return nil
    }

    private func statusText(engine: any EmbeddingEngine) throws -> String {
        let counts = try database.embeddings.counts(model: engine.modelID)
        let indexed = counts.indexedMoments + counts.indexedTranscripts
        return "\(indexed) indexed, \(counts.pendingTotal) waiting, \(counts.failedTotal) failed"
    }
}

struct IndexRound {
    var embedded = 0
    var failed = 0

    var isEmpty: Bool { embedded + failed == 0 }

    static func + (left: IndexRound, right: IndexRound) -> IndexRound {
        IndexRound(embedded: left.embedded + right.embedded, failed: left.failed + right.failed)
    }

    static func += (left: inout IndexRound, right: IndexRound) {
        left = left + right
    }
}

public enum EmbeddingIndexerFault: Error, Equatable, CustomStringConvertible {
    case manyRowsFailed(Int)

    public var description: String {
        switch self {
        case .manyRowsFailed(let count):
            "\(count) rows failed to embed and a known good text failed too, so the model is "
                + "at fault, not the rows. None were marked failed; the worker restarts and "
                + "tries again later."
        }
    }
}
