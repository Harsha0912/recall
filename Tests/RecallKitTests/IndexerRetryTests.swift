import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallTestSupport
import Testing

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

@Test func theIndexerTriesTheModelAgainAfterAFailedLoad() async throws {
    let fixture = try MeaningFixture()
    let rests = IndexerRests()
    let indexer = EmbeddingIndexer(
        database: fixture.database,
        engine: OfflineAtFirstEngine(),
        battery: .never,
        idleSleep: .milliseconds(50),
        modelRetry: .milliseconds(100),
        sleep: { await rests.sleep($0) }
    )

    try await indexer.start()
    await rests.until { await indexer.statusLine().contains("indexed") }

    #expect(await indexer.statusLine().contains("indexed"))
    await indexer.stop()
}
