import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private func searchTools(_ folder: URL) throws -> MCPTools {
    let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let queries = RecallQueries(
        database: db,
        searcher: ServiceSearch(database: db, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    return MCPTools(queries: queries, dataFolder: folder.path)
}

private func search(_ tools: MCPTools, _ query: String, limit: Int? = nil) async throws
    -> SearchReply
{
    var arguments = ["q": JSONValue.string(query)]
    if let limit { arguments["limit"] = .integer(limit) }
    let result = await tools.call("search", arguments: arguments)
    guard case .array(let blocks) = result.objectValue?["content"] else {
        throw APIError.badRequest("Missing content")
    }
    let text = try #require(blocks.first?.objectValue?["text"]?.stringValue)
    if limit == nil { #expect(text.utf8.count <= 480) }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(SearchReply.self, from: Data(text.utf8))
}

@Test func defaultSearchPreviewPreservesRankAndExplicitLimits() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try searchTools(folder)
    let queries = try #require(tools.queries)
    for index in 0..<24 {
        try queries.database.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)),
                appName: "Notebook",
                bundleID: "example.notebook",
                windowTitle: "Shared",
                text: "Project item\(index) detail\(index) report\(index)",
                source: .accessibility
            )
        )
    }
    let preview = try await search(tools, "Project")
    let full = try await search(tools, "Project", limit: 20)
    let more = try await search(tools, "Project", limit: 100)
    let ordinary = try await queries.search(QueryParameters(["q": "Project"]), answerLines: true)
    #expect(ordinary == full)
    #expect(full.results.count == 20)
    #expect(more.results.count == 24)
    #expect(full.results == Array(more.results.prefix(20)))
    #expect(preview.mode == full.mode)
    #expect(preview.note?.contains("Keyword search only") == true)
    #expect(preview.note?.contains("limit=20") == true)
    #expect(!preview.results.isEmpty && preview.results.count < 20)
    #expect(preview.results == Array(full.results.prefix(preview.results.count)))
    let miss = try await search(tools, "Absent")
    #expect(miss.results.isEmpty && miss.note == full.note)
    let invalid = await tools.call("search", arguments: ["q": "Project", "limit": .integer(0)])
    #expect(invalid.objectValue?["isError"] == .bool(true))
}

@Test func defaultSearchMasksBeforeShorteningEscapedEvidence() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try searchTools(folder)
    let queries = try #require(tools.queries)
    let secret = "sk-" + String(repeating: "X", count: 25)
    let heavy = String(repeating: "\"\\\t雪", count: 44)
    let row = Moment(
        timestamp: Date(timeIntervalSince1970: 1_800_000_000),
        appName: "Notebook",
        bundleID: "example.notebook",
        windowTitle: heavy,
        url: "https://example.test/" + String(repeating: "x", count: 600),
        text: "Evidence \(secret) \(heavy) end",
        source: .accessibility
    )
    try queries.database.moments.insert(row)
    let preview = try await search(tools, "Evidence")
    let full = try await search(tools, "Evidence", limit: 20)
    let first = try #require(preview.results.first)
    let original = try #require(full.results.first)
    #expect(first.startedAt == row.timestamp && first.kind == .screen)
    #expect(first.app == row.appName)
    #expect(first.windowTitle == nil && first.url == nil)
    #expect(first.snippet.hasPrefix("Evidence [REDACTED:api-key] "))
    #expect(first.snippet.hasSuffix("…"))
    #expect(original.snippet == "Evidence [REDACTED:api-key] \(heavy) end")
    #expect(original.snippet.hasPrefix(String(first.snippet.dropLast())))
    #expect(original.windowTitle == heavy && original.url == row.url)
    #expect(preview.note?.contains("limit=20") == true)
}

@Test func defaultSearchKeepsAudioIdentityAndWholeMasks() throws {
    let mask = "[REDACTED:api-key]"
    let start = "2025-01-01T00:00:00Z"
    let end = "2025-01-01T00:00:30Z"
    for padding in 0...mask.count {
        let prefix = "Speech " + String(repeating: "x", count: padding)
        let hit: JSONValue = .object([
            "kind": "audio", "startedAt": .string(start), "endedAt": .string(end),
            "stream": "system", "speaker": .string(String(repeating: "雪", count: 500)),
            "snippet": .string(prefix + String(repeating: mask, count: 30)),
        ])
        let data = try MCPSearchPreview.encode(
            .object(["mode": "keyword", "results": .array([hit])])
        )
        #expect(data.count <= 480)
        let reply = try JSONDecoder().decode(JSONValue.self, from: data)
        guard case .array(let shown) = reply.objectValue?["results"] else {
            throw APIError.badRequest("Missing audio results")
        }
        let first = try #require(shown.first?.objectValue)
        #expect(first["kind"] == "audio" && first["stream"] == "system")
        #expect(first["startedAt"] == .string(start) && first["endedAt"] == .string(end))
        #expect(first["speaker"] == nil)
        let snippet = try #require(first["snippet"]?.stringValue)
        #expect(snippet.contains(mask))
        #expect(snippet.replacingOccurrences(of: mask, with: "") == prefix + "…")
    }
}

@Test func defaultSearchPreservesAdjacentEvidenceOnLongLines() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try searchTools(folder)
    let queries = try #require(tools.queries)
    let earlier = "amber " + String(repeating: "lane ", count: 18) + "harbor"
    let later = "amber harbor " + String(repeating: "details ", count: 50)
    try queries.database.moments.insert(
        Moment(
            timestamp: Date(timeIntervalSince1970: 1_800_000_000),
            appName: "Notes",
            bundleID: "test.notes",
            windowTitle: "Map",
            text: earlier + "\n" + later,
            source: .accessibility
        )
    )
    let matches = try queries.database.moments.search("amber harbor")
    let snippet = try #require(matches.first?.snippet)
    #expect(snippet.replacingOccurrences(of: "**", with: "").contains("amber harbor"))
    let reply = try await search(tools, "amber harbor")
    let hit = try #require(reply.results.first)
    #expect(hit.snippet.replacingOccurrences(of: "**", with: "").contains("amber harbor"))
}
