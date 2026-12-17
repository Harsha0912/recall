import Foundation
import RecallCore
import RecallKit
import RecallServer
import RecallStorage
import Testing

@testable import RecallCLI

private struct FixedKeyStore: KeyStore, Sendable {
    let key = DatabaseKey.random()

    func readKey(named name: KeyName) throws -> Data? { key }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

private struct Recorded {
    let folder: URL
    let keyStore = FixedKeyStore()

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-hidden-\(UUID().uuidString)")
        let database = try RecallDatabase.open(in: folder, keyStore: keyStore)
        let config = #"{"claudeHiddenBundleIDs":["com.example.Vault"]}"#
        try Data(config.utf8).write(to: folder.appendingPathComponent(UserSettings.fileName))
        let apps = [
            ("Notes", "com.apple.Notes", "Garden"),
            ("Vault", "com.example.Vault", "Vault keys"),
        ]
        for (app, bundleID, title) in apps {
            try database.moments.insert(
                Moment(
                    timestamp: Date().addingTimeInterval(-300),
                    appName: app,
                    bundleID: bundleID,
                    windowTitle: title,
                    text: "ledger \(title)",
                    source: .accessibility,
                    updatedAt: Date()
                )
            )
        }
    }
}

@Test func theSessionStartHookAndMCPLeaveOutHiddenApps() throws {
    let recorded = try Recorded()
    let queries = try #require(
        try ServerSetup.recordedQueries(
            dataDirectory: recorded.folder,
            keyStore: recorded.keyStore
        )
    )

    let context = try queries.currentContext(QueryParameters([:]))

    #expect(context.contains("Garden"))
    #expect(!context.contains("Vault"))
}

@Test func theSearchPageServerStillShowsHiddenApps() throws {
    let recorded = try Recorded()
    let queries = try #require(
        try ServerSetup.recordedQueries(
            dataDirectory: recorded.folder,
            keyStore: recorded.keyStore,
            hidingFromClaude: false
        )
    )

    #expect(try queries.currentContext(QueryParameters([:])).contains("Vault keys"))
}

@Test func thePromptSubmitHookLeavesOutHiddenApps() throws {
    let recorded = try Recorded()

    let hits = try PromptSubmitHookCommand.keywordHits(
        ["ledger"],
        dataDirectory: recorded.folder,
        keyStore: recorded.keyStore
    )

    #expect(hits.map(\.title) == ["Garden"])
}

@Test func recallSearchLeavesOutHiddenApps() async throws {
    let recorded = try Recorded()
    let database = try #require(
        try RecallDatabase.openForClaude(in: recorded.folder, keyStore: recorded.keyStore)
    )

    let response = try await SearchService(database: database, engine: nil).search(
        SearchRequest(query: "ledger", mode: .keyword)
    )
    let text = SearchItemFormatter.text(response)

    #expect(text.contains("Garden"))
    #expect(!text.contains("Vault"))
}

private struct MovingSearch: SearchProviding {
    let database: RecallDatabase
    let folder: URL
    let destination: URL

    var supportedModes: [SearchMode] { [.keyword] }

    func reading(_ database: RecallDatabase) -> any SearchProviding {
        Self(database: database, folder: folder, destination: destination)
    }

    func search(_ request: SearchRequest) async throws -> SearchReply {
        let reply = try await ServiceSearch(database: database, engine: nil).search(request)
        try #require(reply.results.contains { $0.windowTitle == "Garden" })
        try FileManager.default.moveItem(at: folder, to: destination)
        return reply
    }
}

@Test(arguments: [false, true])
func mcpRejectsHistoryReplacedAtTheSamePath(throughLink: Bool) async throws {
    let recorded = try Recorded()
    let files = FileManager.default
    let link = recorded.folder.appendingPathExtension("link")
    let moved = recorded.folder.appendingPathExtension("previous")
    let folder = throughLink ? link : recorded.folder
    let replacement = throughLink ? recorded.folder.appendingPathExtension("new") : folder
    defer {
        try? files.removeItem(at: recorded.folder)
        try? files.removeItem(at: moved)
        if throughLink {
            try? files.removeItem(at: link)
            try? files.removeItem(at: replacement)
        }
    }
    if throughLink {
        try files.createSymbolicLink(at: link, withDestinationURL: recorded.folder)
    }

    func server() throws -> MCPServer {
        let queries = try #require(
            try ServerSetup.recordedQueries(dataDirectory: folder, keyStore: recorded.keyStore)
        )
        return MCPServer(queries: queries)
    }

    let search = """
        {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search",
        "arguments":{"q":"ledger","mode":"keyword","limit":10}}}
        """
    let prompt = #"{"jsonrpc":"2.0","id":2,"method":"prompts/get","params":{"name":"now"}}"#
    let resource = """
        {"jsonrpc":"2.0","id":3,"method":"resources/read",
        "params":{"uri":"recall://context/current"}}
        """

    func read(_ server: MCPServer, _ request: String) async throws -> (
        error: JSONValue?, text: String
    ) {
        let message = Data(request.utf8)
        let response =
            request == prompt
            ? server.handleSynchronously(message) : await server.handle(message)
        let data = try #require(response)
        let reply = try JSONDecoder().decode([String: JSONValue].self, from: data)
        return (reply["error"]?.objectValue?["code"], String(decoding: data, as: UTF8.self))
    }

    let original = try server()
    for request in [search, prompt, resource] {
        let before = try await read(original, request)
        try #require(before.error == nil && before.text.contains("Garden"))
    }
    let database = try RecallDatabase.open(in: folder, keyStore: recorded.keyStore)
    let moving = RecallQueries(
        database: database,
        searcher: MovingSearch(database: database, folder: folder, destination: moved),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let reader = MCPServer(queries: moving, activity: MCPActivity(dataDirectory: folder))
    let interrupted = try await read(reader, search)
    #expect(interrupted.error == .integer(-32_603))
    #expect(!interrupted.text.contains("Garden"))
    try #require(files.fileExists(atPath: moved.path))
    #expect(!files.fileExists(atPath: folder.path))
    let handshake = #"{"jsonrpc":"2.0","id":4,"method":"initialize"}"#
    _ = reader.handleSynchronously(Data(handshake.utf8))
    try #require(!files.fileExists(atPath: folder.path))

    let current = try RecallDatabase.open(in: replacement, keyStore: recorded.keyStore)
    if throughLink {
        try files.createSymbolicLink(at: link, withDestinationURL: replacement)
    }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    for (title, offset) in [("Garden", 0), ("Cedar", 60)] {
        try current.moments.insert(
            Moment(
                timestamp: start.addingTimeInterval(Double(offset)),
                appName: "Fixture",
                bundleID: "example.fixture",
                windowTitle: title,
                text: "ledger \(title)",
                source: .accessibility
            )
        )
    }
    let removed = try current.deleteRecords(from: start, to: start.addingTimeInterval(10))
    try #require(removed.moments == 1)
    try #require(try current.moments.search("Garden").isEmpty)

    for request in [search, prompt, resource] {
        let stale = try await read(original, request)
        #expect(stale.error == .integer(-32_603))
        #expect(!stale.text.contains("Garden"))
        #expect(!stale.text.contains("Vault"))
    }
    let fresh = try await read(server(), search)
    #expect(fresh.error == nil && fresh.text.contains("Cedar"))
    #expect(!fresh.text.contains("Garden"))
}
