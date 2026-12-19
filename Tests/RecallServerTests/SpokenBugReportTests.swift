import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private let since = "2026-11-30T15:00:00Z"
private let until = "2026-11-30T15:02:00Z"
private let card = "4111 1111 1111 1111"
private let mask = "[REDACTED:card]"

private func time(_ iso: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: iso))
}

private func screen(
    _ iso: String,
    _ app: String,
    _ bundleID: String,
    _ title: String,
    _ text: String
)
    throws -> Moment
{
    Moment(
        timestamp: try time(iso),
        appName: app,
        bundleID: bundleID,
        windowTitle: title,
        text: text,
        source: .accessibility
    )
}

private func speech(_ iso: String, _ text: String) throws -> TranscriptRecord {
    let start = try time(iso)
    return TranscriptRecord(
        stream: .mic,
        startedAt: start,
        endedAt: start.addingTimeInterval(6),
        speaker: "You",
        text: text
    )
}

private func reviewServer(in folder: URL) throws -> MCPServer {
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let moments = [
        try screen("2026-11-30T14:50:00Z", "Mail", "com.apple.mail", "Inbox", "lunch plans"),
        try screen(
            "2026-11-30T15:00:00Z",
            "Sketchpad Beta",
            "com.example.sketchpad",
            "Export",
            "Export as PDF. Sidebar: Layers, Pages"
        ),
        try screen(
            "2026-11-30T15:01:00Z",
            "Sketchpad Beta",
            "com.example.sketchpad",
            "Export failed",
            "Error 412: could not save export. Retry"
        ),
        try screen(
            "2026-11-30T15:01:40Z",
            "Vault",
            "com.example.Vault",
            "Vault keys",
            "vault entries"
        ),
        try screen("2026-11-30T15:10:00Z", "Notes", "com.apple.Notes", "Groceries", "oat milk"),
    ]
    for moment in moments { try database.moments.insert(moment) }
    for record in [
        try speech("2026-11-30T14:52:00Z", "the old build froze on launch"),
        try speech("2026-11-30T15:00:20Z", "I really like the new sidebar, it feels fast"),
        try speech(
            "2026-11-30T15:01:10Z",
            "export breaks every time I press save, it shows error 412"
        ),
        try speech("2026-11-30T15:01:30Z", "the test card \(card) went through though"),
        try speech("2026-11-30T15:10:20Z", "remember to order lunch"),
    ] {
        try database.transcripts.insert(record)
    }
    let shared = database.hiding(ShareFilter(bundleIDs: ["com.example.Vault"], hosts: []))
    return MCPServer(
        queries: RecallQueries(
            database: shared,
            searcher: ServiceSearch(database: shared, engine: nil),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
    )
}

private func toolText(_ server: MCPServer, _ name: String) async throws -> String {
    let message =
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":""# + name
        + #"","arguments":{"since":""# + since + #"","until":""# + until + #""}}}"#
    let data = try #require(await server.handle(Data(message.utf8)))
    let reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let result = try #require(reply["result"] as? [String: Any])
    #expect(result["isError"] as? Bool != true)
    let content = try #require(result["content"] as? [[String: Any]])
    return try #require(content.first?["text"] as? String)
}

@Test func aSpokenReviewRangeGivesAnAgentTheFactsForABugReport() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = try reviewServer(in: folder)
    let timeline = try await toolText(server, "get_timeline")
    let transcript = try await toolText(server, "get_transcript")

    let page = try #require(
        try JSONSerialization.jsonObject(with: Data(timeline.utf8)) as? [String: Any]
    )
    let screens = try #require(page["entries"] as? [[String: Any]]).filter {
        $0["kind"] as? String == "screen"
    }
    #expect(
        Set(screens.compactMap { $0["windowTitle"] as? String }) == ["Export", "Export failed"]
    )
    #expect(timeline.contains("Error 412: could not save export"))
    #expect(transcript.contains("export breaks every time I press save, it shows error 412"))
    #expect(transcript.contains("I really like the new sidebar, it feels fast"))
    #expect(transcript.contains("the test card \(mask) went through though"))

    let both = timeline + transcript
    for absent in [
        card, "Vault", "vault entries", "Inbox", "lunch plans", "Groceries", "oat milk",
        "the old build froze on launch", "remember to order lunch",
    ] {
        #expect(!both.contains(absent), "\(absent)")
    }
}
