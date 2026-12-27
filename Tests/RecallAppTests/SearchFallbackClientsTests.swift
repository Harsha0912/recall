import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallServer
import RecallTestSupport
import Testing

@testable import RecallApp
@testable import RecallStorage

@Test(arguments: [SearchKind.all, .screen], ["orchard", "absent"])
func bothSearchClientsRecoverAfterAnIndexReadFails(kind: SearchKind, query: String) async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0, text: "orchard schedule")
    try fixture.screen(120, text: "telescope repair")
    let context = fixture.context
    let db = context.database
    let start = fixture.start
    try db.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: start,
            endedAt: start.addingTimeInterval(5),
            speaker: "me",
            text: "orchard meeting"
        )
    )
    let engine = HashingEmbeddingEngine()
    let indexer = EmbeddingIndexer(database: db, engine: engine, battery: .never)
    try await indexer.indexAll(now: { start.addingTimeInterval(86_400) })
    let search = ServiceSearch(database: db, engine: engine)
    let panel = PanelSearch(context: context, search: search)
    let server = MCPServer(
        queries: RecallQueries(
            database: db,
            searcher: search,
            control: RecordingControl(dataDirectory: context.dataDirectory),
            dataDirectory: context.dataDirectory
        )
    )

    func mcp(_ mode: SearchMode) async throws -> SearchReply {
        try await SearchDay.call(
            server,
            "search",
            ["q": query, "limit": 5, "kind": kind.rawValue, "mode": mode.rawValue]
        )
    }

    var request = RecallKit.SearchRequest(query: query, mode: .keyword, kind: kind, limit: 40)
    let keywordPanel = try await panel.results(request)
    let keywordMCP = try await mcp(.keyword)
    let expected = query == "absent" ? 0 : (kind == .all ? 2 : 1)
    try #require(keywordPanel.items.count == expected)
    try #require(keywordMCP.results.count == expected)

    request.mode = .hybrid
    let healthyPanel = try await panel.results(request)
    let healthyMCP = try await mcp(.hybrid)
    let distractor = start.addingTimeInterval(120)
    try #require(healthyPanel.items.contains { $0.time == distractor && $0.foundBy == [.meaning] })
    try #require(healthyMCP.results.contains { $0.startedAt == distractor })

    let sql = db.database
    try sql.locked {
        try sql.execute("CREATE TEMP TABLE transcript_embeddings (missing_columns INTEGER)")
    }
    let fallbackPanel = try await panel.results(request)
    let fallbackMCP = try await mcp(.hybrid)
    #expect(fallbackPanel.mode == .keyword)
    #expect(fallbackMCP.mode == .keyword)
    #expect(fallbackPanel.note == "Showing keyword matches. Meaning search is unavailable.")
    #expect(fallbackMCP.note == "Keyword search only. Meaning search failed.")
    #expect(fallbackPanel.items == keywordPanel.items)
    #expect(fallbackMCP.results == keywordMCP.results)

    try sql.locked { try sql.execute("DROP TABLE temp.transcript_embeddings") }
    #expect(try await panel.results(request) == healthyPanel)
    #expect(try await mcp(.hybrid) == healthyMCP)
}
