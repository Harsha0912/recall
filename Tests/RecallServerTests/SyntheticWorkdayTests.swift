import Darwin
import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallServer
import RecallStorage
import RecallTestSupport
import Testing

private struct WorkdayEvent {
    let hour: Int
    let query: String
    let text: String
    let source: SearchResult.Kind?

    var time: Date {
        Date(timeIntervalSince1970: 1_767_603_600 + Double(hour - 9) * 3_600)
    }

    func matches(_ reply: SearchReply) -> Bool {
        guard reply.mode == .keyword else { return false }
        guard let source else { return reply.results.isEmpty }
        guard reply.results.count == 1, let hit = reply.results.first else { return false }
        return hit.kind == source && hit.startedAt == time
            && hit.snippet.replacingOccurrences(of: "**", with: "") == text
            && (source == .audio ? hit.stream == "system" : hit.app == "Notebook")
    }
}

private final class WorkdayScreen: ScreenSnapshotProvider {
    var current: ScreenSnapshot?

    func snapshot() -> ScreenSnapshot? { current }
}

private func mcpSearch(_ server: MCPServer, query: String) async throws -> SearchReply {
    let message = """
        {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{
        "name":"search","arguments":{"q":"\(query)","mode":"keyword"}}}
        """
    let response = await server.handle(Data(message.utf8))
    let data = try #require(response)
    let reply = try JSONDecoder().decode(JSONValue.self, from: data).objectValue
    let result = try #require(reply?["result"]?.objectValue)
    guard reply?["id"] == .integer(1), result["isError"] != .bool(true),
        case .array(let parts) = result["content"], parts.count == 1,
        let text = parts.first?.objectValue?["text"]?.stringValue
    else { throw WorkdayError.invalidReply }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(SearchReply.self, from: Data(text.utf8))
}

private enum WorkdayError: Error {
    case invalidReply
    case invalidSyntheticTranscript
}

@Test func syntheticWorkday() async throws {
    let transcript = ProcessInfo.processInfo.environment["RECALL_WORKDAY_INCLUDED_ASR"]
    if let transcript {
        let words = transcript.lowercased().split { " ,.".contains($0) }
        guard transcript.utf8.count <= 128, transcript.utf8.allSatisfy({ $0 < 128 }),
            words == [
                "saffron", "canyon", "velvet", "cello", "saffron", "canyon", "velvet", "cello",
            ]
        else { throw WorkdayError.invalidSyntheticTranscript }
    }
    let start = DispatchTime.now().uptimeNanoseconds
    let cpu = ProcessUsage.current().cpuSeconds
    let folder = temporaryFolder("recall-workday")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let screen = WorkdayScreen()
    let pipeline = CapturePipeline(provider: screen, store: database.moments, exclusions: .defaults)
    let events = [
        WorkdayEvent(hour: 9, query: "marigold", text: "Draft marigold schedule", source: .screen),
        WorkdayEvent(hour: 11, query: "moonstone", text: "Open moonstone ledger", source: nil),
        WorkdayEvent(
            hour: 13,
            query: transcript == nil ? "cobalt" : "saffron",
            text: transcript ?? "Approve cobalt samples",
            source: .audio
        ),
        WorkdayEvent(hour: 17, query: "juniper", text: "Send juniper summary", source: .screen),
    ]
    let blocked = "com.1password.1password"
    var excluded = false
    for event in events {
        if event.source == .audio {
            try database.transcripts.insert(
                TranscriptRecord(
                    stream: .system,
                    startedAt: event.time,
                    endedAt: event.time.addingTimeInterval(5),
                    text: event.text
                )
            )
        } else {
            screen.current = ScreenSnapshot(
                appName: event.source == nil ? "1Password" : "Notebook",
                bundleID: event.source == nil ? blocked : "test.notebook",
                windowTitle: "Workday \(event.hour)",
                text: event.text,
                capturedAt: event.time
            )
            let outcome = try pipeline.captureOnce()
            if event.source == nil {
                excluded = outcome == .excluded(.blockedApp(bundleID: blocked))
            }
        }
    }
    let queries = RecallQueries(
        database: database,
        searcher: ServiceSearch(database: database, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let server = MCPServer(queries: queries)
    var searchHits = 0
    var mcpHits = 0
    var gaps = 0
    var excludedHits = 0
    for event in events {
        let parameters = QueryParameters(["q": event.query, "mode": "keyword"])
        let search = try await queries.search(parameters)
        let mcp = try await mcpSearch(server, query: event.query)
        if event.matches(search) { searchHits += 1 }
        if event.matches(mcp) { mcpHits += 1 }
        if event.source == nil {
            excludedHits += search.results.count + mcp.results.count
        } else if search.results.isEmpty {
            gaps += 1
        }
    }
    let moments = try database.moments.count()
    let transcripts = try database.transcripts.count()
    let controls = excluded && moments == 2 && transcripts == 1
    #expect(controls)
    #expect(excludedHits == 0)
    #expect(searchHits == events.count)
    #expect(mcpHits == events.count)
    var usage = rusage()
    let measured = getrusage(RUSAGE_SELF, &usage) == 0
    var counts = [
        "queries": events.count,
        "search_correct": searchHits,
        "mcp_correct": mcpHits,
        "missing_events": gaps,
        "excluded_hits": excludedHits,
        "storage_and_exclusion": controls ? 1 : 0,
        "elapsed_us": Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000),
        "cpu_us": Int((ProcessUsage.current().cpuSeconds - cpu) * 1_000_000),
    ]
    if let transcript {
        counts["included_asr_words"] = transcript.split { " ,.".contains($0) }.count
    }
    if measured { counts["test_process_peak_rss_bytes"] = usage.ru_maxrss }
    let report = try JSONEncoder().encode(counts)
    print("WORKDAY_V1 \(String(decoding: report, as: UTF8.self))")
}
