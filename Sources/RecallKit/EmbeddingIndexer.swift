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
        let folder = ModelFolder.standard()
        return EmbeddingIndexer(
            database: context.database,
            engine: EmbeddingEngines.engine(for: context.tier, folder: folder),
            unavailableReason: EmbeddingEngines.unavailableReason(for: context.tier, folder: folder)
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

    /// Embeds rows until none are waiting, and returns how many it embedded.
    /// `recall index run` and tests call this directly.
    @discardableResult
    public func indexAll(now: @Sendable () -> Date = Date.init) async throws -> Int {
        guard let engine else { throw SearchError.meaningUnavailable(unavailableReason) }
        try await engine.prepare()
        try database.embeddings.deleteVectors(notFrom: engine.modelID)
        var total = 0
        while true {
            let embedded = try await indexBatch(engine: engine, now: now())
            if embedded == 0 {
                return total
            }
            total += embedded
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
                let embedded = try await indexBatch(engine: engine, now: Date())
                lastLine = try statusText(engine: engine)
                if embedded == 0 {
                    try? await Task.sleep(for: idleSleep)
                }
            } catch {
                lastLine = "error: \(error)"
                try? await Task.sleep(for: idleSleep)
            }
        }
    }

    /// Loads the model, trying again after a failure with a wait that
    /// doubles each time, up to 30 minutes. Returns false when cancelled.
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

    /// One round: embeds up to `batchSize` moments and as many transcript
    /// segments. Returns how many rows got vectors.
    private func indexBatch(engine: any EmbeddingEngine, now: Date) async throws -> Int {
        let settled = now.addingTimeInterval(-Self.settleDelay)
        let store = database.embeddings
        var saved = 0
        for pending in try store.pendingMoments(
            model: engine.modelID,
            settledBefore: settled,
            limit: batchSize
        ) {
            let chunks = EmbeddingText.chunks(
                of: pending.moment,
                maxCharacters: engine.maxCharacters
            )
            guard !chunks.isEmpty else { continue }
            let vectors = try await engine.embed(chunks, as: .document)
            if try store.save(vectors, for: pending, model: engine.modelID) {
                saved += 1
            }
        }
        for pending in try store.pendingTranscripts(
            model: engine.modelID,
            settledBefore: settled,
            limit: batchSize
        ) {
            let chunks = EmbeddingText.chunks(
                of: pending.record,
                maxCharacters: engine.maxCharacters
            )
            // Text of only line breaks has nothing to embed. It stays
            // waiting, but is never counted, so `indexAll` still ends.
            guard !chunks.isEmpty else { continue }
            let vectors = try await engine.embed(chunks, as: .document)
            if try store.save(vectors, for: pending, model: engine.modelID) {
                saved += 1
            }
        }
        return saved
    }

    private func statusText(engine: any EmbeddingEngine) throws -> String {
        let counts = try database.embeddings.counts(model: engine.modelID)
        let indexed = counts.indexedMoments + counts.indexedTranscripts
        return "\(indexed) indexed, \(counts.pendingTotal) waiting"
    }
}
