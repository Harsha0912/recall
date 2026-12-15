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

private func insertCalls(
    _ test: TestServer,
    zoomStart: Double,
    meetStart: Double,
    meetSpeech: Double = 35
) throws {
    try test.database.moments.insert(zoom(zoomStart, to: meetStart))
    try test.database.moments.insert(
        Moment(
            timestamp: Date(timeIntervalSince1970: meetStart),
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "Google Meet",
            url: "https://meet.google.com/abc-defg-hij",
            text: "",
            source: .accessibility,
            updatedAt: Date(timeIntervalSince1970: meetStart + 315)
        )
    )
    for line in [
        speech(zoomStart, zoomStart + 20, "Zoom opening"),
        speech(zoomStart + 20, zoomStart + 35, "Zoom closing"),
        speech(meetStart, meetStart + meetSpeech, "Meet only"),
    ] {
        try test.database.transcripts.insert(line)
    }
}

@Test func getTranscriptPrefersTheDisplayedMinuteOverACloserStart() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let minute = try #require(QueryParameters.date(from: "2026-01-15 14:05:00"))
    let start = minute.timeIntervalSince1970
    try insertCalls(test, zoomStart: start - 10, meetStart: start + 45)
    let now = minute.addingTimeInterval(420)
    let note = try test.queries.currentContext(QueryParameters([:], now: now))
    try #require(note.contains("Last call: Google Meet, 14:05 to 14:11"))
    let page = try test.queries.transcript(QueryParameters(["call": "14:05"], now: now))
    #expect(page.entries.map(\.text) == ["Meet only"])
}

@Test func getTranscriptNeedsAnExactTimeForTwoStartsInOneMinute() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let minute = try #require(QueryParameters.date(from: "2026-01-15 14:05:00"))
    let start = minute.timeIntervalSince1970
    try insertCalls(test, zoomStart: start, meetStart: start + 45)
    #expect(
        throws: APIError.badRequest("Multiple calls start at 14:05. Use an ISO time with seconds.")
    ) {
        try test.queries.transcript(
            QueryParameters(["call": "14:05"], now: minute.addingTimeInterval(420))
        )
    }
    let page = try test.queries.transcript(QueryParameters(["call": at(start)]))
    #expect(page.entries.map(\.text) == ["Zoom opening", "Zoom closing"])
}

@Test func getTranscriptStopsBeforeTheNextCallOnEveryPage() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try insertCalls(test, zoomStart: 10_000, meetStart: 10_055.5)
    let tools = MCPTools(queries: test.queries, dataFolder: test.folder.path)
    let first = try await read(tools, ["call": .string(at(10_000)), "limit": .integer(1)])
    let page = try #require(first.page)
    let next = try #require(page.nextSince)
    let until = "1970-01-01T02:47:35.500Z"
    #expect(page.note?.contains("until=\(until)") == true)
    let second = try await read(
        tools,
        ["since": .string(next.ISO8601Format()), "until": .string(until)]
    )
    #expect(second.page?.entries.map(\.text) == ["Zoom closing"])
    #expect(second.page?.hasMore == false)
}

@Test func getTranscriptUsesBriefSpeechAsABoundaryButNotACall() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try insertCalls(test, zoomStart: 10_000, meetStart: 10_055, meetSpeech: 5)
    let page = try test.queries.transcript(QueryParameters(["call": at(10_055)]))
    #expect(page.entries.map(\.text) == ["Zoom opening", "Zoom closing"])
}
