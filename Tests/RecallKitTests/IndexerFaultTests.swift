import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

private let poison = "SYNTHETIC-POISON-ROW"
private let dayLater: @Sendable () -> Date = { MeaningFixture.start.addingTimeInterval(86_400) }

private final class PoisonableEngine: EmbeddingEngine, @unchecked Sendable {
    private let wrapped = HashingEmbeddingEngine()
    private let lock = NSLock()
    private var isBroken = false
    private var heals = false
    private var stops = 0

    var modelID: String { wrapped.modelID }
    var dimensions: Int { wrapped.dimensions }
    var maxCharacters: Int { wrapped.maxCharacters }

    var broken: Bool {
        get { lock.withLock { isBroken } }
        set { lock.withLock { isBroken = newValue } }
    }

    var healsOnStop: Bool {
        get { lock.withLock { heals } }
        set { lock.withLock { heals = newValue } }
    }

    var stopCount: Int { lock.withLock { stops } }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        if broken || texts.contains(where: { $0.contains(poison) }) {
            throw EmbeddingWorkerError.crashed(signal: SIGSEGV)
        }
        return try await wrapped.embed(texts, as: purpose)
    }

    func stop() async {
        lock.withLock {
            stops += 1
            if heals { isBroken = false }
        }
    }
}

private final class SleepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var durations: [Duration] = []

    var all: [Duration] { lock.withLock { durations } }

    func record(_ duration: Duration) -> Int {
        lock.withLock {
            durations.append(duration)
            return durations.count
        }
    }
}

@Test func badRowsAtTheHeadOfTheQueueAreMarkedAndEverythingElseIsIndexed() async throws {
    let fixture = try MeaningFixture()
    for index in 0..<5 {
        try fixture.addMoment("ordinary note number \(index)", minutes: Double(index))
    }
    for index in 0..<3 {
        try fixture.addMoment("bad \(poison) row \(index)", minutes: Double(100 + index))
    }
    for index in 0..<3 {
        try fixture.addTranscript("we talked about item \(index)", minutes: Double(index))
    }
    let engine = PoisonableEngine()
    let indexer = EmbeddingIndexer(database: fixture.database, engine: engine, battery: .never)

    let embedded = try await indexer.indexAll(now: dayLater)

    let counts = try fixture.database.embeddings.counts(model: engine.modelID)
    #expect(embedded == 8)
    #expect(counts.failedMoments == 3)
    #expect(counts.indexedMoments == 5)
    #expect(counts.indexedTranscripts == 3)
    #expect(counts.pendingTotal == 0)
    #expect(engine.stopCount >= 1)
}

@Test func aBrokenWorkerMarksNothingAndBacksOffUntilAGoodRoundResetsIt() async throws {
    let fixture = try MeaningFixture()
    for index in 0..<3 {
        try fixture.addMoment("ordinary note number \(index)", minutes: Double(index))
    }
    let engine = PoisonableEngine()
    engine.broken = true
    let log = SleepLog()
    let rests = IndexerRests()
    let wait = Duration.seconds(7)
    let database = fixture.database
    let indexer = EmbeddingIndexer(
        database: database,
        engine: engine,
        battery: .never,
        idleSleep: wait,
        sleep: { duration in
            let count = log.record(duration)
            rests.record()
            if count == 1 {
                let counts = try? database.embeddings.counts(model: engine.modelID)
                #expect(counts?.failedTotal == 0)
                #expect(counts?.pendingMoments == 3)
            }
            if count == 2 {
                engine.broken = false
            }
            if count == 3 {
                engine.broken = true
                for index in 0..<3 {
                    _ = try? fixture.addMoment(
                        "later note number \(index)",
                        minutes: Double(10 + index)
                    )
                }
            }
            if count >= 4 {
                try? await Task.sleep(for: .seconds(3_600))
            }
        },
        now: dayLater
    )

    try await indexer.start()
    await rests.until { log.all.count >= 4 }
    await indexer.stop()

    let counts = try fixture.database.embeddings.counts(model: engine.modelID)
    #expect(Array(log.all.prefix(4)) == [wait, wait * 2, wait, wait])
    #expect(counts.failedTotal == 0)
    #expect(counts.indexedMoments == 3)
    #expect(counts.pendingMoments == 3)
}

@Test func aWorkerThatRecoversAfterARestartIndexesTheWholeStreak() async throws {
    let fixture = try MeaningFixture()
    for index in 0..<3 {
        try fixture.addMoment("ordinary note number \(index)", minutes: Double(index))
    }
    let engine = PoisonableEngine()
    engine.broken = true
    engine.healsOnStop = true
    let indexer = EmbeddingIndexer(database: fixture.database, engine: engine, battery: .never)

    let embedded = try await indexer.indexAll(now: dayLater)

    let counts = try fixture.database.embeddings.counts(model: engine.modelID)
    #expect(embedded == 3)
    #expect(counts.indexedMoments == 3)
    #expect(counts.failedTotal == 0)
    #expect(engine.stopCount == 1)
}

private final class HangingEngine: EmbeddingEngine, @unchecked Sendable {
    private let wrapped = HashingEmbeddingEngine()
    private let lock = NSLock()
    private var log: [String] = []
    private var waiter: CheckedContinuation<Void, Never>?
    let embedding: AsyncStream<Void>
    private let embeddingSignal: AsyncStream<Void>.Continuation

    init() {
        (embedding, embeddingSignal) = AsyncStream.makeStream()
    }

    var modelID: String { wrapped.modelID }
    var dimensions: Int { wrapped.dimensions }
    var maxCharacters: Int { wrapped.maxCharacters }

    var events: [String] { lock.withLock { log } }

    func record(_ event: String) {
        lock.withLock { log.append(event) }
    }

    func prepare() async throws {
        record("prepare")
    }

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        record("embedStart")
        await withCheckedContinuation { continuation in
            lock.withLock { waiter = continuation }
            embeddingSignal.yield()
        }
        for _ in 0..<50 {
            await Task.yield()
        }
        record("embedEnd")
        throw EmbeddingWorkerError.crashed(signal: SIGKILL)
    }

    func stop() async {
        let pending = lock.withLock {
            log.append("stop")
            defer { waiter = nil }
            return waiter
        }
        pending?.resume()
    }
}

@Test func stopReturnsOnlyAfterTheLoopHasEndedAndLeavesNoWorker() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("ordinary note", minutes: 0)
    let engine = HangingEngine()
    let indexer = EmbeddingIndexer(
        database: fixture.database,
        engine: engine,
        battery: .never,
        sleep: { _ in },
        now: dayLater
    )
    try await indexer.start()
    var embeddings = engine.embedding.makeAsyncIterator()
    _ = await embeddings.next()

    await indexer.stop()
    engine.record("stopReturned")

    let events = engine.events
    #expect(Array(events.suffix(3)) == ["embedEnd", "stop", "stopReturned"])
    #expect(!events.drop { $0 != "stop" }.contains("prepare"))
    #expect(await indexer.statusLine() == "stopped")
}
