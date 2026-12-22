import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private actor ChangingEngine: EmbeddingEngine {
    private let base = HashingEmbeddingEngine()
    private let folder: URL
    private(set) var calls = 0
    nonisolated let modelID = HashingEmbeddingEngine().modelID
    nonisolated let dimensions = HashingEmbeddingEngine().dimensions
    nonisolated let maxCharacters = HashingEmbeddingEngine().maxCharacters

    init(folder: URL) { self.folder = folder }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        calls += 1
        try Data(#"{"claudeHiddenBundleIDs":["com.example.app\#(calls)"]}"#.utf8)
            .write(to: folder.appendingPathComponent(UserSettings.fileName))
        return try await base.embed(texts, as: purpose)
    }
}

@Test func anAIAppIsToldToTryAgainWhenTheRulesKeepChanging() async throws {
    let folder = temporaryFolder()
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try database.moments.insert(
        Moment(
            timestamp: Date().addingTimeInterval(-300),
            appName: "Garden",
            bundleID: "com.example.garden",
            windowTitle: "Garden",
            text: "ledger Garden",
            source: .accessibility
        )
    )
    let engine = ChangingEngine(folder: folder)
    let queries = RecallQueries(
        database: database,
        searcher: ServiceSearch(database: database, engine: engine),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let message =
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","#
        + #""params":{"name":"search","arguments":{"q":"ledger"}}}"#

    let data = try #require(await MCPServer(queries: queries).handle(Data(message.utf8)))
    let reply = try JSONDecoder().decode(JSONValue.self, from: data)
    let result = try #require(reply.objectValue?["result"]?.objectValue)

    #expect(result["isError"] == .bool(true))
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.contains("The sharing settings kept changing during the search. Try again."))
    #expect(!text.contains("Garden"))
    #expect(await engine.calls == 3)
}
