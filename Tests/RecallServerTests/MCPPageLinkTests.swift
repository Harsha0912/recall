import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

private let pagePort = 4_242
private let linkPrefix = "http://127.0.0.1:4242/ui/#at="

private func tool(_ server: MCPServer, _ name: String, _ arguments: JSONValue) async throws
    -> String
{
    let request = JSONValue.object([
        "jsonrpc": "2.0", "id": .integer(1), "method": "tools/call",
        "params": .object(["name": .string(name), "arguments": arguments]),
    ])
    let reply = try #require(await server.handle(try ServerJSON.encoder.encode(request)))
    let value = try JSONDecoder().decode(JSONValue.self, from: reply)
    let result = try #require(value.objectValue?["result"]?.objectValue)
    #expect(result["isError"] != .bool(true))
    guard case .array(let blocks) = result["content"] else { return "" }
    return try #require(blocks.first?.objectValue?["text"]?.stringValue)
}

private func items(_ text: String, key: String) throws -> [[String: JSONValue]] {
    let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    guard case .array(let list) = value.objectValue?[key] else { return [] }
    return list.compactMap(\.objectValue)
}

private func startedAt(_ item: [String: JSONValue]) throws -> Date {
    let text = try #require(item["startedAt"]?.stringValue)
    return try #require(ISO8601DateFormatter().date(from: text))
}

private func expectPageLink(_ link: String?, near date: Date) throws {
    let link = try #require(link)
    #expect(link.hasPrefix(linkPrefix))
    let seconds = try #require(Int(link.dropFirst(linkPrefix.count)))
    #expect(abs(Double(seconds) - date.timeIntervalSince1970) < 1)
    #expect(URLComponents(string: link)?.fragment == "at=\(seconds)")
}

private func expectNoSecret(_ text: String, token: String) {
    #expect(!text.contains("ticket"))
    #expect(!text.contains("token="))
    #expect(!text.contains(token))
}

private func insertNotes(_ test: TestServer, count: Int) throws -> Date {
    let base = (Date().timeIntervalSince1970 - 600).rounded(.down)
    for index in 0..<count {
        try test.database.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: base + Double(index)),
                appName: "Notebook",
                bundleID: "example.notebook",
                windowTitle: "Linked notes \(index)",
                text: "Linkable item\(index) detail\(index) report\(index)",
                source: .accessibility
            )
        )
    }
    return Date(timeIntervalSince1970: base)
}

@Test func searchHitsLinkToTheirMomentOnTheSearchPage() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    _ = try insertNotes(test, count: 24)
    let server = MCPServer(queries: test.queries, pagePort: pagePort)
    let preview = try await tool(server, "search", .object(["q": "Linkable"]))
    #expect(preview.utf8.count <= MCPSearchPreview.budget)
    let full = try await tool(server, "search", .object(["q": "Linkable", "limit": .integer(20)]))
    for text in [preview, full] {
        let hits = try items(text, key: "results")
        #expect(!hits.isEmpty)
        for hit in hits {
            try expectPageLink(hit["link"]?.stringValue, near: try startedAt(hit))
        }
        expectNoSecret(text, token: test.token)
    }
    #expect(try items(full, key: "results").count == 20)
}

@Test func searchLinesCarryTheLinkInsideThePreviewBudget() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    _ = try insertNotes(test, count: 24)
    let server = MCPServer(queries: test.queries, pagePort: pagePort)
    for limit in [nil, 5] as [Int?] {
        var arguments: [String: JSONValue] = ["q": "Linkable", "format": "lines"]
        if let limit { arguments["limit"] = .integer(limit) }
        let text = try await tool(server, "search", .object(arguments))
        let hits = text.split(separator: "\n").filter { $0.first?.isNumber == true }
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { $0.contains(" " + linkPrefix) })
        if limit == nil, hits.count > 1 {
            #expect(hits.reduce(0) { $0 + $1.utf8.count + 1 } <= MCPSearchPreview.budget)
        }
        expectNoSecret(text, token: test.token)
    }
}

@Test func timelineEntriesAndActivityLinesLinkToTheSearchPage() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let first = try insertNotes(test, count: 3)
    let server = MCPServer(queries: test.queries, pagePort: pagePort)

    let timeline = try await tool(server, "get_timeline", .object([:]))
    let entries = try items(timeline, key: "entries")
    #expect(!entries.isEmpty)
    for entry in entries {
        try expectPageLink(entry["link"]?.stringValue, near: try startedAt(entry))
    }
    expectNoSecret(timeline, token: test.token)

    let activity = try await tool(server, "get_recent_activity", .object([:]))
    let lines = activity.split(separator: "\n").dropFirst()
    #expect(!lines.isEmpty)
    #expect(lines.allSatisfy { $0.contains(" " + linkPrefix) })
    #expect(activity.contains(SearchPageLink.at(first, port: pagePort)))
    expectNoSecret(activity, token: test.token)
}

@Test func theTicketLinkGainsTheMomentAfterTheTicket() throws {
    let ticket = try #require(URL(string: "http://127.0.0.1:3939/ui/#ticket=abc"))
    let link = SearchPageLink.adding(at: 1_797_240_600, to: ticket)
    #expect(link.absoluteString == "http://127.0.0.1:3939/ui/#ticket=abc&at=1797240600")
    let bare = try #require(URL(string: "http://127.0.0.1:3939/ui/"))
    #expect(SearchPageLink.adding(at: 5, to: bare).absoluteString.hasSuffix("/ui/#at=5"))
    let moment = Date(timeIntervalSince1970: 1_797_240_600.75)
    #expect(SearchPageLink.at(moment, port: 3_939) == "http://127.0.0.1:3939/ui/#at=1797240600")
}

@Test func instructionsSayHowTheUserOpensALink() {
    let instructions = MCPServer.instructions(timeZone: .current)
    #expect(instructions.contains("`recall ui --at N`"))
    #expect(instructions.contains("at= in the link"))
}
