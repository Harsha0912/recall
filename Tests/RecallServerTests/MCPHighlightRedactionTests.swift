import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private let placeholder = "plc8kx3mq7"
private let githubPlaceholder = "ghp_" + String(repeating: "Pl4cEh0ld", count: 4)
private let bearerPlaceholder = "PlaceholderToken0123456789"

private let githubBody = String(githubPlaceholder.dropFirst(4))

@Test func snippetsMaskSecretsThatSearchHighlightsSplit() {
    let cases: [(plain: String, highlighted: [String], secret: String)] = [
        (
            "password: \(placeholder)",
            ["**password**: \(placeholder)", "password: **\(placeholder)**"], placeholder
        ),
        (
            "PASSWORD=\(placeholder)",
            ["**PASSWORD**=\(placeholder)", "PASSWORD=**\(placeholder)**"], placeholder
        ),
        (
            "Authorization: Bearer \(bearerPlaceholder)",
            ["Authorization: **Bearer** \(bearerPlaceholder)"], bearerPlaceholder
        ),
        ("token \(githubPlaceholder)", ["token **ghp**_" + githubBody], githubBody),
    ]
    for (plain, highlighted, secret) in cases {
        #expect(!MCPTools.outgoing(plain).contains(secret))
        for text in highlighted {
            let shown = MCPTools.outgoingSnippet(text)
            #expect(!shown.contains(secret), "\(text)")
            #expect(!shown.contains("**"), "\(text)")
        }
    }
}

@Test func snippetsWithholdWhenThePassesDisagree() {
    let label = "SPRING_DATASOURCE_HIKARI_CONNECTION_POOL_**DB**_PASSWORD="
    let disagreeing = [
        "**note**\(githubPlaceholder) **password**: \(placeholder)",
        label + "\(placeholder) \(githubPlaceholder)",
        label + String(repeating: "x", count: 63) + "**tail**",
    ]
    for text in disagreeing {
        #expect(MCPTools.outgoingSnippet(text) == MCPTools.withheldSnippet, "\(text)")
    }
}

@Test func snippetsNeverRevealShortOrOverlappingSecrets() {
    let cases: [(text: String, secret: String)] = [
        ("**PIN**: 4321", "4321"), ("PIN: **4321**", "4321"), ("**PIN** code: 4321", "4321"),
        ("password: **ab12**", "ab12"), ("**pwd**=q9", "q9"),
        ("**password**: \(placeholder) Bearer \(bearerPlaceholder)", placeholder),
        ("password: **\(placeholder)** **Bearer** \(bearerPlaceholder)", bearerPlaceholder),
        ("**token**: \(githubPlaceholder) **PIN**: 4321", "4321"),
        ("login **pass**\u{200C}word: \(placeholder) ok", placeholder),
        ("login **password**\u{200C}= \(placeholder)", placeholder),
    ]
    for (text, secret) in cases {
        let shown = MCPTools.outgoingSnippet(text)
        #expect(!shown.contains(secret), "\(text)")
        #expect(
            !MCPTools.outgoing(text.replacingOccurrences(of: "**", with: "", options: .literal))
                .contains(secret)
        )
    }
}

@Test func snippetsKeepHighlightedContextWhenThePassesAgree() {
    let kept = MCPTools.outgoingSnippet("**deploy** notes password: \(placeholder)")
    #expect(kept.hasPrefix("**deploy** notes password: [REDACTED:"))
    #expect(!kept.contains(placeholder))
    let value = MCPTools.outgoingSnippet("password: **\(placeholder)**")
    #expect(value == MCPTools.outgoing("password: \(placeholder)"))
}

@Test func snippetsKeepHighlightsWhereNothingIsSecret() {
    let texts = [
        "**deploy** notes ready", "雪が**降る**日 ✅ café", "**a**·**b** 2+2=4", "**",
        "Review the **Atlas** board at 10:12", "**password** reset page opened",
        "e\u{301} 👨‍👩‍👧 **x**", "plain text without markers",
    ]
    for text in texts {
        #expect(MCPTools.outgoingSnippet(text) == text)
        #expect(MCPTools.outgoingSnippet(text) == MCPTools.outgoing(text))
    }
}

@Test func evidenceExcerptsStripHighlightsBeforeInvisibleJoiners() {
    let hit = SearchResult(
        kind: .screen,
        startedAt: Date(timeIntervalSince1970: 1_741_078_800),
        snippet: "login **pass**\u{200C}word: \(placeholder) ok",
        app: "Browser"
    )
    let reply = SearchReply(mode: .keyword, results: [hit])
    let text = MCPSearchEvidence.text(reply, now: Date(timeIntervalSince1970: 1_741_080_000))
    #expect(!text.contains(placeholder))
}

@Test func evidenceExcerptsWithholdWhenOnlyTheHighlightedTextIsMasked() {
    let snippet = "**curl**\u{200C} -u builder:\(placeholder) https://example.test/build"
    #expect(MCPTools.outgoingSnippet(snippet) == MCPTools.withheldSnippet)
    let hit = SearchResult(
        kind: .screen,
        startedAt: Date(timeIntervalSince1970: 1_741_078_800),
        snippet: snippet,
        app: "Terminal"
    )
    let reply = SearchReply(mode: .keyword, results: [hit])
    let text = MCPSearchEvidence.text(reply, now: Date(timeIntervalSince1970: 1_741_080_000))
    #expect(!text.contains(placeholder))
    #expect(text.contains("\"" + MCPTools.withheldSnippet + "\""))
    let ordinary = SearchResult(
        kind: .screen,
        startedAt: Date(timeIntervalSince1970: 1_741_078_800),
        snippet: "Review the **Atlas** board at 10:12",
        app: "Browser"
    )
    let plain = MCPSearchEvidence.text(
        SearchReply(mode: .keyword, results: [ordinary]),
        now: Date(timeIntervalSince1970: 1_741_080_000)
    )
    #expect(plain.contains("\"Review the Atlas board at 10:12\""))
}

@Test func textOutsideSearchSnippetsKeepsItsMarkers() {
    let text = "x = 2**32; y = f(**kwargs); glob src/**/*.swift; **Password**: ask ops"
    #expect(MCPTools.outgoing(text) == text)
    let json = MCPTools.masked(.object(["text": .string(text), "snippet": .string(text)]))
    #expect(json.objectValue?["text"] == .string(text))
    let plain = text.replacingOccurrences(of: "**", with: "", options: .literal)
    #expect(json.objectValue?["snippet"] == .string(MCPTools.outgoing(plain)))
}

private func highlightTools(_ folder: URL) throws -> MCPTools {
    let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let start = Date(timeIntervalSince1970: 1_741_078_800)
    try db.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: start,
            endedAt: start.addingTimeInterval(6),
            speaker: "Me",
            text: "staging password: \(placeholder) for the demo"
        )
    )
    try db.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: start.addingTimeInterval(60),
            endedAt: start.addingTimeInterval(66),
            speaker: "Me",
            text: "deploy finished on staging"
        )
    )
    let filler = String(repeating: "release checklist item ", count: 12)
    try db.moments.insert(
        Moment(
            timestamp: start.addingTimeInterval(120),
            appName: "Terminal",
            bundleID: "example.terminal",
            windowTitle: "notes",
            text: filler + "password: \(placeholder) " + filler,
            source: .accessibility
        )
    )
    let queries = RecallQueries(
        database: db,
        searcher: ServiceSearch(database: db, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    return MCPTools(queries: queries, dataFolder: folder.path)
}

private func searchText(_ tools: MCPTools, _ arguments: [String: JSONValue]) async throws
    -> String
{
    let result = await tools.call("search", arguments: arguments)
    try #require(result.objectValue?["isError"] != .bool(true))
    guard case .array(let blocks) = result.objectValue?["content"] else {
        throw APIError.badRequest("Missing content")
    }
    return try #require(blocks.first?.objectValue?["text"]?.stringValue)
}

@Test func searchFormatsMaskSecretsBesideHighlights() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try highlightTools(folder)
    let formats: [(arguments: [String: JSONValue], full: Bool)] = [
        ([:], false), (["format": "json"], false),
        (["format": "json", "limit": .integer(20)], true),
        (["format": "lines"], true), (["format": "lines", "limit": .integer(20)], true),
        (["format": "compact", "limit": .integer(20)], true), (["group": "day"], true),
    ]
    for query: JSONValue in ["password", .string(placeholder), "staging password"] {
        for (format, full) in formats {
            var arguments = format
            arguments["q"] = query
            arguments["mode"] = "keyword"
            let text = try await searchText(tools, arguments)
            #expect(!text.contains(placeholder), "\(arguments)")
            #expect(!full || text.contains("REDACTED"), "\(arguments)")
        }
    }
}

@Test func searchFormatsKeepHighlightsOnOrdinaryHits() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = try highlightTools(folder)
    for format: [String: JSONValue] in [
        ["format": "json", "limit": .integer(20)], ["format": "lines"],
    ] {
        var arguments = format
        arguments["q"] = "deploy"
        arguments["mode"] = "keyword"
        let text = try await searchText(tools, arguments)
        #expect(text.contains("**deploy** finished on staging"), "\(arguments)")
    }
}
