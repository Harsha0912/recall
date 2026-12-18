import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private func makeTools(_ folder: URL, meaning: Bool) async throws -> MCPTools {
    let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    for (index, passage) in MeaningSearchSamples.passages.enumerated() {
        try db.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: 1_800_000_000 + Double(index) * 3_600),
                appName: passage.app,
                bundleID: "example.app\(index)",
                windowTitle: passage.title,
                url: index == 0 ? "https://example.com/trip?token=abcdef123456" : nil,
                text: passage.text,
                source: .accessibility
            )
        )
    }
    let engine = meaning ? HashingEmbeddingEngine() : nil
    if let engine {
        _ = try await EmbeddingIndexer(database: db, engine: engine, battery: .never)
            .indexAll(now: { Date(timeIntervalSince1970: 1_900_000_000) })
    }
    let queries = RecallQueries(
        database: db,
        searcher: ServiceSearch(database: db, engine: engine),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    return MCPTools(queries: queries, dataFolder: folder.path)
}

private func answer(_ tools: MCPTools, _ arguments: [String: JSONValue]) async throws -> String {
    let result = await tools.call("search", arguments: arguments)
    guard case .array(let blocks) = result.objectValue?["content"] else {
        throw APIError.badRequest("Missing content")
    }
    return try #require(blocks.first?.objectValue?["text"]?.stringValue)
}

private func reply(_ json: String) throws -> SearchReply {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(SearchReply.self, from: Data(json.utf8))
}

@Test func linesListTheSameMatchesInTheSameOrderAsJSON() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try await makeTools(folder, meaning: true)
    let day = RecallQueries.dayFormatter(.current)
    let clock = DayRecap.clockFormatter(.current)
    for limit in [nil, 5, 20] as [Int?] {
        var jsonBytes = 0
        var linesBytes = 0
        var hitCount = 0
        for question in MeaningSearchSamples.questions {
            var arguments: [String: JSONValue] = ["q": .string(question.query)]
            if let limit { arguments["limit"] = .integer(limit) }
            let json = try await answer(tools, arguments)
            arguments["format"] = "lines"
            let lines = try await answer(tools, arguments)
            jsonBytes += json.utf8.count
            linesBytes += lines.utf8.count
            let hits = try reply(json).results
            let shown = lines.split(separator: "\n").filter { $0.first?.isNumber == true }
            hitCount += shown.count
            if limit != nil { #expect(shown.count == hits.count, "\(question.query)") }
            for (index, (hit, line)) in zip(hits, shown).enumerated() {
                let time = day.string(from: hit.startedAt) + " " + clock.string(from: hit.startedAt)
                #expect(line.hasPrefix("\(index + 1). \(time) \(hit.kind.rawValue)"))
                guard limit != nil else { continue }
                #expect(line.hasSuffix(": " + MCPSearchLines.flat(hit.snippet)))
            }
        }
        if let limit { #expect(linesBytes < jsonBytes, "limit \(limit)") }
        let label = limit.map { "\($0)" } ?? "preview"
        print(
            "MCP_LINES_BYTES questions=\(MeaningSearchSamples.questions.count) "
                + "limit=\(label) lineHits=\(hitCount) "
                + "jsonBytes=\(jsonBytes) linesBytes=\(linesBytes) "
                + "jsonTokensEstimate=\(jsonBytes / 4) linesTokensEstimate=\(linesBytes / 4)"
        )
    }
}

@Test func searchAnswersJSONAsBeforeUnlessAskedForLines() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try await makeTools(folder, meaning: false)
    let queries = try #require(tools.queries)
    for limit in [nil, 5] as [Int?] {
        var arguments: [String: JSONValue] = ["q": "Safari"]
        var strings = ["q": "Safari"]
        if let limit {
            arguments["limit"] = .integer(limit)
            strings["limit"] = String(limit)
        }
        let plain = try await answer(tools, arguments)
        arguments["format"] = "json"
        #expect(try await answer(tools, arguments) == plain)

        let found = try await queries.search(QueryParameters(strings), answerLines: true)
        let data = try ServerJSON.encoder.encode(found)
        let masked = MCPTools.masked(try JSONDecoder().decode(JSONValue.self, from: data))
        var expected = try ServerJSON.encoder.encode(masked)
        if limit == nil { expected = try MCPSearchPreview.encode(masked) }
        #expect(plain == String(decoding: expected, as: UTF8.self))
    }

    let preview = try await answer(tools, ["q": "Safari", "format": "lines"])
    #expect(try await answer(tools, ["q": "Safari", "format": "compact"]) == preview)
    let grouped = await tools.call(
        "search",
        arguments: ["q": "Safari", "format": "compact", "group": "day"]
    )
    #expect(grouped.objectValue?["isError"] == .bool(true))
    let wrong = await tools.call("search", arguments: ["q": "Safari", "format": "xml"])
    #expect(wrong.objectValue?["isError"] == .bool(true))
    let search = try #require(MCPTools.definitions.first?.objectValue)
    let properties = search["inputSchema"]?.objectValue?["properties"]?.objectValue
    #expect(
        properties?["format"]?.objectValue?["enum"]
            == .array(["json", "lines", "compact", "evidence"])
    )
}

@Test func linesMaskSecretsAndStayOneLinePerMatch() async throws {
    let token = "ghp_" + String(repeating: "a1B2", count: 9)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try await makeTools(folder, meaning: false)
    let queries = try #require(tools.queries)
    try queries.database.moments.insert(
        Moment(
            timestamp: Date(timeIntervalSince1970: 1_800_500_000),
            appName: "Terminal",
            bundleID: "com.apple.Terminal",
            windowTitle: "export GH=\(token)",
            text: "deploy notes\npassword: hunter2\n\u{1B}[0m done",
            source: .accessibility
        )
    )
    let arguments: [String: JSONValue] = ["q": "deploy", "limit": .integer(5), "format": "lines"]
    let lines = try await answer(tools, arguments)
    #expect(lines.hasPrefix("1. "))
    #expect(lines.contains("Terminal"))
    #expect(!lines.contains(token))
    #expect(!lines.contains("hunter2"))
    let hidden = lines.unicodeScalars.filter { $0.properties.generalCategory == .control }
    #expect(hidden.allSatisfy { $0 == "\n" })

    let asked: [String: JSONValue] = ["q": "Confirmation", "limit": .integer(5), "format": "lines"]
    let trip = try await answer(tools, asked)
    #expect(trip.contains("(example.com)"))
    #expect(!trip.contains("abcdef123456"))
}

@Test func compactSearchKeepsEveryApprovalConditionInTheToolReply() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try await makeTools(folder, meaning: false)
    let queries = try #require(tools.queries)
    for index in 1...8 {
        let start = Date(timeIntervalSince1970: 1_800_500_000 + Double(index) * 60)
        try queries.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: start,
                endedAt: start.addingTimeInterval(12),
                speaker: "Reviewer",
                text: "Linden item \(index). Wait for approval \(index)."
            )
        )
    }

    let text = try await answer(
        tools,
        ["q": "Linden", "format": "compact", "limit": .integer(100), "mode": "keyword"]
    )
    #expect(text.contains("#1 audio Reviewer"))
    let rows = text.split(separator: "\n").filter { $0.first?.isNumber == true }
    #expect(rows.count == 8)
    for index in 1...8 {
        #expect(rows.contains { $0.contains("Wait for approval \(index).") })
    }
}
