import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import Testing

/// The hashing engine, except that the first model load fails, like a
/// download at login before Wi-Fi is up.
private final class OfflineAtFirstEngine: EmbeddingEngine, @unchecked Sendable {
    private let wrapped = HashingEmbeddingEngine()
    private let lock = NSLock()
    private var failuresLeft = 1

    var modelID: String { wrapped.modelID }
    var dimensions: Int { wrapped.dimensions }
    var maxCharacters: Int { wrapped.maxCharacters }

    func prepare() async throws {
        let fail = lock.withLock { () -> Bool in
            defer { failuresLeft -= 1 }
            return failuresLeft > 0
        }
        if fail { throw URLError(.notConnectedToInternet) }
        try await wrapped.prepare()
    }

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        try await wrapped.embed(texts, as: purpose)
    }
}

/// A failed first model load is tried again, and indexing then starts.
@Test func theIndexerTriesTheModelAgainAfterAFailedLoad() async throws {
    let fixture = try MeaningFixture()
    let indexer = EmbeddingIndexer(
        database: fixture.database,
        engine: OfflineAtFirstEngine(),
        battery: .never,
        idleSleep: .milliseconds(50),
        modelRetry: .milliseconds(100)
    )

    try await indexer.start()
    for _ in 0..<100 where await !indexer.statusLine().contains("indexed") {
        try await Task.sleep(for: .milliseconds(20))
    }

    #expect(await indexer.statusLine().contains("indexed"))
    await indexer.stop()
}
