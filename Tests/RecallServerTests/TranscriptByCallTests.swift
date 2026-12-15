import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

private func at(_ seconds: Double) -> String {
    Date(timeIntervalSince1970: seconds).ISO8601Format()
}

private func speech(_ start: Double, _ end: Double, _ text: String) -> TranscriptRecord {
    TranscriptRecord(
        stream: .system,
        startedAt: Date(timeIntervalSince1970: start),
        endedAt: Date(timeIntervalSince1970: end),
        speaker: "them",
        text: text
    )
}

private func zoom(_ start: Double, to end: Double) -> Moment {
    Moment(
        timestamp: Date(timeIntervalSince1970: start),
        appName: "zoom.us",
        bundleID: "us.zoom.xos",
        windowTitle: "Zoom Meeting",
        text: "",
        source: .accessibility,
        updatedAt: Date(timeIntervalSince1970: end)
    )
}

private func read(_ tools: MCPTools, _ args: [String: JSONValue]) async throws
    -> (page: RecordPage?, error: String?)
{
    let result = await tools.call("get_transcript", arguments: args)
    guard case .array(let blocks) = result.objectValue?["content"] else {
        throw APIError.badRequest("Missing content")
    }
    let text = try #require(blocks.first?.objectValue?["text"]?.stringValue)
    if result.objectValue?["isError"] == .bool(true) { return (nil, text) }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return (try decoder.decode(RecordPage.self, from: Data(text.utf8)), nil)
}

private func callTools() async throws -> (TestServer, MCPTools) {
    let test = try await TestServer.start()
    try test.database.moments.insert(zoom(10_000, to: 10_600))
    for record in [
        speech(5_000, 5_010, "before the call"),
        speech(10_010, 10_100, "hello everyone"),
        speech(10_100, 10_200, "first the agenda"),
        speech(10_200, 10_300, "bye for now"),
        speech(20_000, 20_010, "after the call"),
    ] {
        try test.database.transcripts.insert(record)
    }
    return (test, MCPTools(queries: test.queries, dataFolder: test.folder.path))
}

@Test func getTranscriptReadsOnlyTheLinesOfOneCall() async throws {
    let (test, tools) = try await callTools()
    defer { test.stop() }

    let call = try await read(tools, ["call": .string(at(10_060))])

    let texts = call.page?.entries.map(\.text)
    #expect(texts == ["hello everyone", "first the agenda", "bye for now"])
    #expect(call.page?.hasMore == false)
}

@Test func getTranscriptPagesThroughACall() async throws {
    let (test, tools) = try await callTools()
    defer { test.stop() }

    let first = try await read(tools, ["call": .string(at(10_000)), "limit": .integer(2)])
    let page = try #require(first.page)
    let next = try #require(page.nextSince)
    let until = at(10_601)
    let second = try await read(
        tools,
        ["since": .string(next.ISO8601Format()), "until": .string(until), "limit": .integer(2)]
    )

    #expect(page.entries.map(\.text) == ["hello everyone", "first the agenda"])
    #expect(page.note?.contains("until=\(until)") == true)
    #expect(second.page?.entries.map(\.text) == ["bye for now"])
    #expect(second.page?.hasMore == false)
}

@Test func getTranscriptRejectsATimeWithNoCall() async throws {
    let (test, tools) = try await callTools()
    defer { test.stop() }

    let none = try await read(tools, ["call": .string(at(20_000))])

    #expect(none.error?.hasPrefix("No call starts within 5 min of call=") == true)
}

@Test func getTranscriptTakesCallAlone() async throws {
    let (test, tools) = try await callTools()
    defer { test.stop() }

    let since = try await read(tools, ["call": .string(at(10_000)), "since": "2h"])
    let count = try await read(tools, ["call": .string(at(10_000)), "conversations": .integer(1)])

    let message = "Use call alone, not with since, until or conversations."
    #expect(since.error == message)
    #expect(count.error == message)
}

@Test func getTranscriptFindsNoCallInAnAppHiddenFromClaude() async throws {
    let (test, _) = try await callTools()
    defer { test.stop() }
    let hidden = test.queries.hiding(ShareFilter(bundleIDs: ["us.zoom.xos"]))
    let tools = MCPTools(queries: hidden, dataFolder: test.folder.path)

    let call = try await read(tools, ["call": .string(at(10_000))])

    #expect(call.error?.hasPrefix("No call starts within 5 min of call=") == true)
}
