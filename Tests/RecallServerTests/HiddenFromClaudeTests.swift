import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private let hidden = ShareFilter(bundleIDs: ["com.example.Vault"], hosts: ["bank.example"])

private func seed(_ database: RecallDatabase, at time: Date) throws {
    let moments: [(String, String, String, String?)] = [
        ("Notes", "com.apple.Notes", "Garden", nil),
        ("Vault", "com.example.Vault", "Vault keys", nil),
        ("Safari", "com.apple.Safari", "Bank statement", "https://www.bank.example/statement"),
    ]
    for (app, bundleID, title, url) in moments {
        try database.moments.insert(
            Moment(
                timestamp: time,
                appName: app,
                bundleID: bundleID,
                windowTitle: title,
                url: url,
                text: "ledger \(title)",
                source: .accessibility
            )
        )
    }
}

private func claudeServer() throws -> MCPServer {
    let folder = temporaryFolder()
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try seed(database, at: Date().addingTimeInterval(-300))
    let day = try #require(
        Calendar(identifier: .gregorian).date(
            from: DateComponents(year: 2001, month: 1, day: 12, hour: 10)
        )
    )
    try seed(database, at: day)
    let shared = database.hiding(hidden)
    return MCPServer(
        queries: RecallQueries(
            database: shared,
            searcher: ServiceSearch(database: shared, engine: nil),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
    )
}

private func reply(_ server: MCPServer, _ method: String, _ params: String) async throws
    -> String
{
    let message = #"{"jsonrpc":"2.0","id":1,"method":""# + method + #"","params":"# + params + "}"
    let data = try #require(await server.handle(Data(message.utf8)))
    return String(decoding: data, as: UTF8.self)
}

private func expectOnlyTheSharedApp(_ text: String) {
    #expect(text.contains("Garden"))
    #expect(!text.contains("Vault"))
    #expect(!text.contains("Bank statement"))
    #expect(!text.contains("bank.example"))
}

@Test func theSearchToolLeavesOutHiddenAppsAndSites() async throws {
    let text = try await reply(
        try claudeServer(),
        "tools/call",
        #"{"name":"search","arguments":{"q":"ledger","kind":"screen"}}"#
    )

    expectOnlyTheSharedApp(text)
}

@Test func theCurrentContextToolLeavesOutHiddenAppsAndSites() async throws {
    let text = try await reply(
        try claudeServer(),
        "tools/call",
        #"{"name":"get_current_context","arguments":{}}"#
    )

    expectOnlyTheSharedApp(text)
}

@Test func theTimelineToolLeavesOutHiddenAppsAndSites() async throws {
    let text = try await reply(
        try claudeServer(),
        "tools/call",
        #"{"name":"get_timeline","arguments":{"since":"2001-01-12","until":"2001-01-13"}}"#
    )

    expectOnlyTheSharedApp(text)
}

@Test func theContextResourceLeavesOutHiddenAppsAndSites() async throws {
    let text = try await reply(
        try claudeServer(),
        "resources/read",
        #"{"uri":"recall://context/current"}"#
    )

    expectOnlyTheSharedApp(text)
}

@Test func theStandupPromptLeavesOutHiddenAppsAndSites() async throws {
    let text = try await reply(
        try claudeServer(),
        "prompts/get",
        #"{"name":"standup","arguments":{"date":"2001-01-12"}}"#
    )

    expectOnlyTheSharedApp(text)
}

@Test func theNowLineSkipsAHiddenAppThatIsInFront() throws {
    let folder = temporaryFolder()
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let now = Date()
    let moments: [(String, String, Double)] = [
        ("Notes", "com.apple.Notes", -300),
        ("Vault", "com.example.Vault", -60),
    ]
    for (app, bundleID, offset) in moments {
        try database.moments.insert(
            Moment(
                timestamp: now.addingTimeInterval(offset),
                appName: app,
                bundleID: bundleID,
                windowTitle: "\(app) window",
                text: "",
                source: .accessibility
            )
        )
    }
    let shared = database.hiding(hidden)
    let queries = RecallQueries(
        database: shared,
        searcher: ServiceSearch(database: shared, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )

    let note = try queries.currentContext(minutes: 30, until: now)

    let opening = RecallQueries.openingLine(at: now, timeZone: .current)
    #expect(note.hasPrefix(opening + "\nNow: Notes: Notes window\n"))
    #expect(!note.contains("Vault"))
}
