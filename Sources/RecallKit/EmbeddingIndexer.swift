import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage

public actor EmbeddingIndexer: CaptureSource {
    public nonisolated let name = "Meaning index"

    public static let settleDelay: TimeInterval = 60
    public static let idleCountInterval: TimeInterval = 300

    static func shouldCount(round: IndexRound, countedAt: Date?, now: Date) -> Bool {
        guard let countedAt, round.isEmpty else { return true }
        return now.timeIntervalSince(countedAt) >= idleCountInterval
    }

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
    private var countedAt: Date?
    private var chromeCache: [String: ChromeEntry] = [:]
    private var chromeGeneration: Int64?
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
    static let mostInterruptions = 20
    public static let probeText = "Recall checks that the embedding model answers."

    @discardableResult
    public func indexAll(now: @Sendable () -> Date = Date.init) async throws -> Int {
        guard let engine else { throw SearchError.meaningUnavailable(unavailableReason) }
        try await engine.prepare()
        try database.embeddings.deleteVectors(notFrom: engine.modelID)
        var embedded = 0
        var interruptions = 0
        while true {
            let round = try await indexRound(engine: engine, now: now())
            embedded += round.embedded
            guard round.isEmpty else {
                interruptions = 0
                continue
            }
            interruptions += 1
            guard round.isInterrupted, interruptions < Self.mostInterruptions else {
                return embedded
            }
        }
    }

    private func runLoop(engine: any EmbeddingEngine) async {
        guard await loadModel(engine) else { return }
        while !Task.isCancelled {
            if battery.shouldWait {
                lastLine = "waiting: on battery below \(Int(BatteryCheck.threshold * 100))%"
                countedAt = nil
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
                let time = now()
                if Self.shouldCount(round: round, countedAt: countedAt, now: time) {
                    lastLine = try statusText(engine: engine)
                    countedAt = time
                }
                if round.isEmpty {
                    await sleep(idleSleep)
                }
            } catch {
                lastLine = "error: \(error)"
                countedAt = nil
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
                countedAt = nil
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
        after mark: PendingWatermark? = nil,
        canRefresh: Bool = true
    ) async throws -> IndexRound {
        let settled = now.addingTimeInterval(-Self.settleDelay)
        let store = database.embeddings
        let model = engine.modelID
        var pending = try store.pendingMoments(
            model: model,
            settledBefore: settled,
            limit: batchSize,
            after: mark?.momentRowID ?? 0
        )
        let chrome = try cachedChrome(for: pending, now: now)
        let generation = chromeGeneration
        for index in pending.indices
        where chrome[Self.appKey(pending[index].moment)]?.isEmpty == false {
            pending[index].chromeGeneration = generation
        }
        var moments = try await index(
            pending,
            engine: engine,
            isStale: { row in
                try row.chromeGeneration.map { try store.deletions() != $0 } ?? false
            },
            plan: { row in
                try Self.momentPlan(
                    row,
                    store: store,
                    engine: engine,
                    chrome: chrome[Self.appKey(row.moment)] ?? []
                )
            },
            markFailed: { try store.markFailed($0, model: model) }
        )
        moments.isInterrupted = try !pending.isEmpty && store.deletions() != generation
        if canRefresh, moments.isEmpty, moments.isInterrupted {
            return try await indexRound(engine: engine, now: now, canRefresh: false)
        }
        let transcripts = try await index(
            try store.pendingTranscripts(
                model: model,
                settledBefore: settled,
                limit: batchSize,
                after: mark?.transcriptID ?? 0
            ),
            engine: engine,
            plan: { pending in
                let pieces = EmbeddingText.chunks(
                    of: pending.record,
                    maxCharacters: engine.maxCharacters
                )
                guard !pieces.isEmpty else { return nil }
                return EmbedPlan(pieces: pieces) { try store.save($0, for: pending, model: model) }
            },
            markFailed: { try store.markFailed($0, model: model) }
        )
        return moments + transcripts
    }

    static let chromeSample = 200

    static func appKey(_ moment: Moment) -> String {
        moment.bundleID.isEmpty ? moment.appName : moment.bundleID
    }

    static let chromeLifetime: TimeInterval = 600

    func cachedChrome(for pending: [PendingMoment], now: Date) throws -> [String: Set<String>] {
        guard !pending.isEmpty else { return [:] }
        let generation = try database.embeddings.deletions()
        if generation != chromeGeneration {
            chromeCache.removeAll()
            chromeGeneration = generation
        }
        var result: [String: Set<String>] = [:]
        var stale: [Moment] = []
        for row in pending {
            let key = Self.appKey(row.moment)
            if let entry = chromeCache[key],
                (0..<Self.chromeLifetime).contains(now.timeIntervalSince(entry.at))
            {
                result[key] = entry.chrome
            } else {
                stale.append(row.moment)
            }
        }
        for (key, lines) in try Self.chromeByApp(for: stale, moments: database.moments) {
            chromeCache[key] = ChromeEntry(chrome: lines, at: now)
            result[key] = lines
        }
        return result
    }

    static func chromeByApp(
        for pending: [PendingMoment],
        moments: MomentStore
    ) throws -> [String: Set<String>] {
        try chromeByApp(for: pending.map(\.moment), moments: moments)
    }

    static func chromeByApp(
        for shown: [Moment],
        moments: MomentStore
    ) throws -> [String: Set<String>] {
        var chrome: [String: Set<String>] = [:]
        for key in Set(shown.map { appKey($0) }) where !key.isEmpty {
            let recent = try moments.recentMoments(
                from: .distantPast,
                to: .distantFuture,
                app: key,
                limit: chromeSample
            )
            chrome[key] = ChromeLines.detect(recent.reversed().map(\.text))
        }
        return chrome
    }

    static func momentPlan(
        _ pending: PendingMoment,
        store: EmbeddingStore,
        engine: any EmbeddingEngine,
        chrome: Set<String> = []
    ) throws -> EmbedPlan? {
        let model = engine.modelID
        let pieces = EmbeddingText.chunks(
            of: pending.moment,
            maxCharacters: engine.maxCharacters,
            chrome: chrome
        )
        guard !pieces.isEmpty else { return nil }
        let keys = pieces.map { EmbeddingStore.chunkKey(model: model, text: $0) }
        var known = try store.storedChunkKeys(keys)
        var missing: [(key: Data, text: String)] = []
        for (key, text) in zip(keys, pieces) where known.insert(key).inserted {
            missing.append((key, text))
        }
        return EmbedPlan(pieces: missing.map(\.text)) { vectors in
            let fresh = Dictionary(
                zip(missing.map(\.key), vectors),
                uniquingKeysWith: { first, _ in first }
            )
            let chunks = keys.map { ChunkVector(key: $0, vector: fresh[$0]) }
            return try store.save(chunks, for: pending, model: model)
        }
    }

    private func index<Pending>(
        _ rows: [Pending],
        engine: any EmbeddingEngine,
        isStale: (Pending) throws -> Bool = { _ in false },
        plan: (Pending) throws -> EmbedPlan?,
        markFailed: (Pending) throws -> Bool
    ) async throws -> IndexRound {
        var round = IndexRound()
        var streak: [Pending] = []
        for row in rows {
            if try isStale(row) { continue }
            guard let work = try plan(row) else {
                round.failed += try markFailed(row) ? 1 : 0
                continue
            }
            if work.pieces.isEmpty {
                round.embedded += try work.save([]) ? 1 : 0
                continue
            }
            guard let vectors = try await vectors(for: work.pieces, engine: engine) else {
                streak.append(row)
                if streak.count >= Self.faultStreak {
                    round += try await retryAfterRestart(
                        streak,
                        engine: engine,
                        plan: plan,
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
            round.embedded += try work.save(vectors) ? 1 : 0
        }
        if !streak.isEmpty {
            round += try await retryAfterRestart(
                streak,
                engine: engine,
                plan: plan,
                markFailed: markFailed
            )
        }
        return round
    }

    private func retryAfterRestart<Pending>(
        _ streak: [Pending],
        engine: any EmbeddingEngine,
        plan: (Pending) throws -> EmbedPlan?,
        markFailed: (Pending) throws -> Bool
    ) async throws -> IndexRound {
        await engine.stop()
        try await requireHealthy(engine, streak: streak.count)
        var round = IndexRound()
        for row in streak {
            guard let work = try plan(row) else { continue }
            if let vectors = try await embedOnce(work.pieces, engine: engine) {
                round.embedded += try work.save(vectors) ? 1 : 0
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

struct ChromeEntry {
    var chrome: Set<String>
    var at: Date
}

struct EmbedPlan {
    var pieces: [String]
    var save: ([[Float]]) throws -> Bool
}

struct IndexRound {
    var embedded = 0
    var failed = 0
    var isInterrupted = false

    var isEmpty: Bool { embedded + failed == 0 }

    static func + (left: IndexRound, right: IndexRound) -> IndexRound {
        IndexRound(
            embedded: left.embedded + right.embedded,
            failed: left.failed + right.failed,
            isInterrupted: left.isInterrupted || right.isInterrupted
        )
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
