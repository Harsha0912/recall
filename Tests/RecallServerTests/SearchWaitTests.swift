import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private let base = HashingEmbeddingEngine()

private struct WaitingEngine: EmbeddingEngine {
    let duringWait: @Sendable () throws -> Void
    var modelID: String { base.modelID }
    var dimensions: Int { base.dimensions }
    var maxCharacters: Int { base.maxCharacters }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        try duringWait()
        return try await base.embed(texts, as: purpose)
    }
}

@Test(arguments: ["search", "ask", "json", "evidence"])
func serverAnswersFollowTheHistoryAfterTheModelWait(tool: String) async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let start = Date().addingTimeInterval(-86_400)
    let rows = [
        ("Cedar", "com.example.notes", 0.0), ("Garden", "com.example.notes", 3_600),
        ("Vault", "com.example.vault", 3_600),
    ]
    for (title, bundleID, offset) in rows {
        try database.moments.insert(
            Moment(
                timestamp: start.addingTimeInterval(offset),
                appName: "Fixture",
                bundleID: bundleID,
                windowTitle: title,
                text: "ledger totals \(title)",
                source: .accessibility
            )
        )
    }
    try database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: start,
            endedAt: start.addingTimeInterval(5),
            speaker: "Me",
            text: "ledger totals Willow"
        )
    )
    _ = try await EmbeddingIndexer(database: database, engine: base, battery: .never)
        .indexAll(now: { Date() })
    let engine = WaitingEngine {
        _ = try database.deleteRecords(from: start, to: start.addingTimeInterval(10))
    }
    let shared = database.hiding(ShareFilter(bundleIDs: ["com.example.vault"], hosts: []))
    let queries = RecallQueries(
        database: shared,
        searcher: ServiceSearch(database: shared, engine: engine),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )

    let text: String
    if tool == "json" {
        let reply = try await queries.search(QueryParameters(["q": "ledger totals"]))
        text = String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
    } else {
        let name = tool == "ask" ? "ask" : "search"
        let format = tool == "evidence" ? #","format":"evidence""# : ""
        let message =
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":""# + name
            + #"","arguments":{"q":"ledger totals""# + format + "}}}"
        let data = try #require(await MCPServer(queries: queries).handle(Data(message.utf8)))
        text = String(decoding: data, as: UTF8.self)
    }

    #expect(text.contains("Garden"))
    for gone in ["Cedar", "Willow", "Vault"] { #expect(!text.contains(gone)) }
}
