import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage

/// Gives every saved moment and transcript segment its vectors, in the
/// background, so meaning search can find it.
///
/// The app runs it as one of its capture sources. Each round it asks the
/// database for rows without vectors, embeds a small batch and saves it.
/// When nothing is waiting it sleeps. New rows, rows whose text changed
/// (the database dropped their old vectors) and rows from a different model
/// all look the same to it: rows without vectors.
///
/// It runs at background priority and waits while the Mac is on low
/// battery. Pausing recording does not stop it, because it records nothing.
public actor EmbeddingIndexer: CaptureSource {
    public nonisolated let name = "Meaning index"

    /// How long a row must stay unchanged before it is embedded.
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

    /// - Parameters:
    ///   - engine: The tier's engine. Nil leaves the indexer idle, with
    ///     `unavailableReason` as its status.
    ///   - batchSize: Rows per round. Small rounds keep each database write
    ///     short, so screen capture never waits long for the connection.
    ///   - modelRetry: The first wait after the model failed to load (for
    ///     example offline at login). It doubles each time, up to 30 minutes.
    public init(
        database: RecallDatabase,
        engine: (any EmbeddingEngine)?,
        unavailableReason: String = "no embedding engine",
        battery: BatteryCheck = .live,
        batchSize: Int = 16,
        idleSleep: Duration = .seconds(30),
        modelRetry: Duration = .seconds(60)
    ) {
        self.modelRetry = modelRetry
        self.database = database
        self.engine = engine
        self.unavailableReason = unavailableReason
        self.battery = battery
        self.batchSize = batchSize
        self.idleSleep = idleSleep
    }

    /// The indexer the app runs: the tier's model from the standard model
    /// folder, downloaded on first start.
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
        task?.cancel()
        task = Task(priority: .background) { await self.runLoop(engine: engine) }
    }

    public func stop() async {
        task?.cancel()
        task = nil
        lastLine = "stopped"
    }

    public func apply(_ state: RecordingState) async {}

    public func statusLine() async -> String {
        lastLine
    }

    public static let attemptsPerRow = 3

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
                try? await Task.sleep(for: idleSleep)
                continue
            }
            do {
                let round = try await indexRound(engine: engine, now: Date())
                lastLine = try statusText(engine: engine)
                if round.isEmpty {
                    try? await Task.sleep(for: idleSleep)
                }
            } catch {
                lastLine = "error: \(error)"
                try? await Task.sleep(for: idleSleep)
                guard await loadModel(engine) else { return }
            }
        }
    }

    private func loadModel(_ engine: any EmbeddingEngine) async -> Bool {
        var wait = modelRetry
        while !Task.isCancelled {
            do {
                lastLine = "loading \(engine.modelID)"
                try await engine.prepare()
                try database.embeddings.deleteVectors(notFrom: engine.modelID)
                return true
            } catch {
                lastLine = "waiting for the model (\(error)), trying again in \(wait)"
                try? await Task.sleep(for: wait)
                wait = min(wait * 2, .seconds(30 * 60))
            }
        }
        return false
    }

    private func indexRound(engine: any EmbeddingEngine, now: Date) async throws -> IndexRound {
        let settled = now.addingTimeInterval(-Self.settleDelay)
        let store = database.embeddings
        let model = engine.modelID
        let moments = try await index(
            try store.pendingMoments(model: model, settledBefore: settled, limit: batchSize),
            engine: engine,
            chunks: { EmbeddingText.chunks(of: $0.moment, maxCharacters: engine.maxCharacters) },
            save: { try store.save($0, for: $1, model: model) },
            markFailed: { try store.markFailed($0, model: model) }
        )
        let transcripts = try await index(
            try store.pendingTranscripts(model: model, settledBefore: settled, limit: batchSize),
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
        for row in rows {
            let pieces = chunks(row)
            guard !pieces.isEmpty else { continue }
            if let vectors = try await vectors(for: pieces, engine: engine) {
                round.embedded += try save(vectors, row) ? 1 : 0
            } else {
                round.failed += try markFailed(row) ? 1 : 0
            }
        }
        return round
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
}
