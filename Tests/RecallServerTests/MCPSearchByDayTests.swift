import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private let token = "ghp_" + String(repeating: "a1B2", count: 9)
private let words = ["north", "river", "stone", "maple", "cloud", "ember", "quartz", "willow"]

private func dayTools(_ folder: URL) throws -> MCPTools {
    let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    for index in 0..<60 {
        let tail = words.map { "\($0)\(index)" }.joined(separator: " ")
        try db.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: 1_797_000_000 + Double(index) * 7_200),
                appName: "Terminal",
                bundleID: "com.apple.Terminal",
                windowTitle: "deploy \(index) GH=\(token)",
                text: "deploy password: hunter2 " + tail,
                source: .accessibility
            )
        )
    }
    let queries = RecallQueries(
        database: db,
        searcher: ServiceSearch(database: db, engine: nil),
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

private let tails: Set<String> = [MCPSearchLines.dayHint, MCPSearchPreview.hint, "No results."]

private func hitBody(_ text: String) -> String {
    text.split(separator: "\n").map(String.init)
        .filter { !$0.hasPrefix("Note: ") && !tails.contains($0) }
        .joined(separator: "\n")
}

private func ungrouped(_ text: String) -> [String] {
    var heading = ""
    var lines: [String] = []
    for line in text.split(separator: "\n").map(String.init) {
        guard line.first?.isNumber == true else {
            heading = line
            continue
        }
        guard let space = line.firstIndex(of: " ") else { continue }
        lines.append(String(line[...space]) + heading + String(line[space...]))
    }
    return lines
}

@Test func dayGroupsFollowTheUsersTimeZoneAndKeepRankNumbers() throws {
    let late = Date(timeIntervalSince1970: 1_797_345_000)
    let reply = SearchReply(
        mode: .keyword,
        results: [
            SearchResult(
                kind: .screen,
                startedAt: late.addingTimeInterval(3_600),
                snippet: "after midnight",
                app: "Xcode"
            ),
            SearchResult(kind: .audio, startedAt: late, snippet: "before midnight", speaker: "Me"),
            SearchResult(
                kind: .screen,
                startedAt: late.addingTimeInterval(7_200),
                snippet: "later",
                app: "Safari"
            ),
        ]
    )
    let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
    let angeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let inTokyo = MCPSearchLines.text(reply, preview: false, byDay: true, timeZone: tokyo)
    let tokyoLines = [
        "Wed Dec 16",
        "1. 00:30 screen Xcode: after midnight",
        "3. 01:30 screen Safari: later",
        "Tue Dec 15",
        "2. 23:30 audio Me: before midnight",
    ]
    #expect(inTokyo == tokyoLines.joined(separator: "\n"))
    let inAngeles = MCPSearchLines.text(reply, preview: false, byDay: true, timeZone: angeles)
    let angelesLines = [
        "Tue Dec 15",
        "1. 07:30 screen Xcode: after midnight",
        "2. 06:30 audio Me: before midnight",
        "3. 08:30 screen Safari: later",
    ]
    #expect(inAngeles == angelesLines.joined(separator: "\n"))
    let empty = SearchReply(mode: .keyword, results: [])
    #expect(MCPSearchLines.text(empty, preview: false, byDay: true) == "No results.")
}

@Test func searchWithoutGroupAnswersExactlyAsBefore() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try dayTools(folder)
    let queries = try #require(tools.queries)
    for limit in [nil, 20] as [Int?] {
        var arguments: [String: JSONValue] = ["q": "deploy"]
        var strings = ["q": "deploy"]
        if let limit {
            arguments["limit"] = .integer(limit)
            strings["limit"] = String(limit)
        }
        let found = try await queries.search(QueryParameters(strings), answerLines: true)
        let data = try ServerJSON.encoder.encode(found)
        let masked = MCPTools.masked(try JSONDecoder().decode(JSONValue.self, from: data))
        var expected = try ServerJSON.encoder.encode(masked)
        if limit == nil { expected = try MCPSearchPreview.encode(masked) }
        #expect(try await answer(tools, arguments) == String(decoding: expected, as: UTF8.self))

        arguments["format"] = "lines"
        let lines = MCPSearchLines.text(found, preview: limit == nil)
        #expect(try await answer(tools, arguments) == lines)
    }
}

@Test func groupByDayShowsTheSameRankedLinesUnderDayHeadings() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try dayTools(folder)
    let flat: [String: JSONValue] = ["q": "deploy", "limit": .integer(100), "format": "lines"]
    let lines = try await answer(tools, flat)
        .split(separator: "\n").map(String.init).filter { $0.first?.isNumber == true }
    #expect(lines.count >= 30)

    let grouped: [String: JSONValue] = ["q": "deploy", "limit": .integer(100), "group": "day"]
    let text = try await answer(tools, grouped)
    var asLines = grouped
    asLines["format"] = "lines"
    #expect(try await answer(tools, asLines) == text)
    #expect(hitBody(text).utf8.count <= DayGrouping.budget)
    #expect(text.hasSuffix(MCPSearchLines.dayHint))
    let shown = ungrouped(text)
    try #require(!shown.isEmpty && shown.count < lines.count)
    var numbers: [Int] = []
    for line in shown {
        let number = try #require(Int(line.prefix { $0.isNumber }))
        try #require(lines.indices.contains(number - 1))
        numbers.append(number)
        #expect(line == lines[number - 1])
    }
    #expect(Set(numbers) == Set(1...shown.count))
    #expect(!text.contains(token))
    #expect(!text.contains("hunter2"))

    let preview = try await answer(tools, ["q": "deploy", "group": "day"])
    #expect(hitBody(preview).utf8.count <= MCPSearchPreview.budget)
    #expect(preview.hasSuffix(MCPSearchPreview.hint))
}

@Test func groupRejectsOtherValuesAndJSON() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try dayTools(folder)
    let week = await tools.call("search", arguments: ["q": "deploy", "group": "week"])
    #expect(week.objectValue?["isError"] == .bool(true))
    let json = await tools.call(
        "search",
        arguments: ["q": "deploy", "group": "day", "format": "json"]
    )
    #expect(json.objectValue?["isError"] == .bool(true))
    let search = try #require(MCPTools.definitions.first?.objectValue)
    let properties = search["inputSchema"]?.objectValue?["properties"]?.objectValue
    #expect(properties?["group"]?.objectValue?["enum"] == .array(["day"]))
}
