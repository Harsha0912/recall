import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

enum HistoryChange: String, CaseIterable, Sendable {
    case deleted, moved, replaced, relinked
}

private struct SameKey: KeyStore {
    let key = DatabaseKey.random()

    func readKey(named name: KeyName) throws -> Data? { key }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

private struct ChangingSearch: SearchProviding {
    let database: RecallDatabase
    let change: @Sendable () throws -> Void

    var supportedModes: [SearchMode] { [.keyword] }

    func reading(_ database: RecallDatabase) -> any SearchProviding {
        Self(database: database, change: change)
    }

    func search(_ request: SearchRequest) async throws -> SearchReply {
        let reply = try KeywordSearch(database: database).search(request)
        try #require(reply.results.contains { $0.windowTitle == "Garden" })
        try change()
        return reply
    }
}

private struct MovableHistory: Sendable {
    let root = temporaryFolder("recall-moved")
    let key = SameKey()
    var folder: URL { root.appendingPathComponent("history") }
    var aside: URL { root.appendingPathComponent("aside") }
    var target: URL { root.appendingPathComponent("target") }
    var other: URL { root.appendingPathComponent("other") }

    init(linked: Bool = false) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if linked {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: target)
        }
        try save("Garden", in: open(folder))
        try hide("example.old", in: folder)
    }

    func open(_ folder: URL) throws -> RecallDatabase {
        try RecallDatabase.open(in: folder, keyStore: key)
    }

    func hide(_ bundleID: String, in folder: URL) throws {
        try Data(#"{"claudeHiddenBundleIDs":["\#(bundleID)"]}"#.utf8)
            .write(to: folder.appendingPathComponent(UserSettings.fileName))
    }

    func save(_ title: String, app: String = "example.notes", in database: RecallDatabase) throws {
        try database.moments.insert(
            Moment(
                timestamp: Date().addingTimeInterval(-60),
                appName: "Notes",
                bundleID: app,
                windowTitle: title,
                text: "ledger \(title)",
                source: .accessibility,
                updatedAt: Date()
            )
        )
    }

    func apply(_ change: HistoryChange) throws {
        let files = FileManager.default
        switch change {
        case .deleted:
            try files.removeItem(at: folder)
        case .moved:
            try files.moveItem(at: folder, to: aside)
        case .replaced:
            try files.moveItem(at: folder, to: aside)
            try fill(folder)
        case .relinked:
            try fill(other)
            try files.removeItem(at: folder)
            try files.createSymbolicLink(at: folder, withDestinationURL: other)
        }
    }

    private func fill(_ folder: URL) throws {
        let database = try open(folder)
        try save("Cedar", in: database)
        try save("Vault", app: "example.new", in: database)
        try hide("example.new", in: folder)
    }

    func queries(during change: (@Sendable () throws -> Void)? = nil) throws -> RecallQueries {
        let database = try open(folder)
        return RecallQueries(
            database: database,
            searcher: change.map { ChangingSearch(database: database, change: $0) }
                ?? KeywordSearch(database: database),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
    }

    var hasStatus: Bool {
        FileManager.default.fileExists(atPath: ClaudeStatusFile.url(in: folder).path)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private let historyRequests = [
    """
    {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search",
    "arguments":{"q":"ledger","mode":"keyword","limit":10}}}
    """,
    #"{"jsonrpc":"2.0","id":1,"method":"prompts/get","params":{"name":"now"}}"#,
    #"{"jsonrpc":"2.0","id":1,"method":"resources/read","params":{"uri":"recall://context/current"}}"#,
]

private func ask(_ server: MCPServer, _ request: String) async throws -> (code: Int?, text: String)
{
    let data = try #require(await server.handle(Data(request.utf8)))
    let reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    return (
        (reply["error"] as? [String: Any])?["code"] as? Int, String(decoding: data, as: UTF8.self)
    )
}

private func expectMoved(_ reply: (code: Int?, text: String), _ note: String) {
    #expect(reply.code == -32_603, "\(note)")
    #expect(reply.text.contains("then reconnect"), "\(note)")
    for title in ["Garden", "Cedar", "Vault"] {
        #expect(!reply.text.contains(title), "\(note) \(title)")
    }
}

@Test(arguments: HistoryChange.allCases)
func aConnectionStopsAnsweringOnceItsHistoryChanges(change: HistoryChange) async throws {
    let history = try MovableHistory(linked: change == .relinked)
    defer { history.remove() }
    let server = MCPServer(
        queries: try history.queries(),
        activity: MCPActivity(dataDirectory: history.folder)
    )
    for request in historyRequests {
        let reply = try await ask(server, request)
        try #require(reply.code == nil && reply.text.contains("Garden"))
    }
    #expect(history.hasStatus)

    try history.apply(change)
    for request in historyRequests {
        expectMoved(try await ask(server, request), "\(change)")
    }
    let hello = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#
    #expect(try await ask(server, hello).code == nil)
    #expect(!history.hasStatus)
    if change == .deleted || change == .moved {
        #expect(!FileManager.default.fileExists(atPath: history.folder.path))
        return
    }
    let fresh = MCPServer(queries: try history.queries())
    for request in historyRequests {
        let reply = try await ask(fresh, request)
        #expect(reply.code == nil && reply.text.contains("Cedar"))
        #expect(!reply.text.contains("Garden") && !reply.text.contains("Vault"))
    }
}

@Test(arguments: HistoryChange.allCases)
func aHistoryThatChangesDuringASearchIsNotReturned(change: HistoryChange) async throws {
    let history = try MovableHistory(linked: change == .relinked)
    defer { history.remove() }
    let server = MCPServer(
        queries: try history.queries { try history.apply(change) },
        activity: MCPActivity(dataDirectory: history.folder)
    )
    expectMoved(try await ask(server, historyRequests[0]), "\(change)")
    #expect(!history.hasStatus)
}

@Test func theSameHistoryBackInPlaceAnswersAgain() async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    let server = MCPServer(queries: try history.queries())
    try history.apply(.moved)
    expectMoved(try await ask(server, historyRequests[0]), "moved")
    try FileManager.default.moveItem(at: history.aside, to: history.folder)
    #expect(try await ask(server, historyRequests[0]).text.contains("Garden"))
}

@Test(arguments: HistoryChange.allCases)
func copyContextRefusesAChangedHistory(change: HistoryChange) throws {
    let history = try MovableHistory(linked: change == .relinked)
    defer { history.remove() }
    let queries = try history.queries()
    #expect(try queries.contextToCopy(using: ClaudeSharing()).contains("Garden"))
    try history.apply(change)
    #expect(throws: HistoryMoved.self) { try queries.contextToCopy(using: ClaudeSharing()) }
}

@Test(arguments: [false, true])
func recallsOwnCleanupKeepsAConnectionOpen(linked: Bool) async throws {
    let history = try MovableHistory(linked: linked)
    defer { history.remove() }
    let server = MCPServer(queries: try history.queries())
    let writer = try history.open(history.folder)
    try history.save("Birch", in: writer)
    _ = try writer.deleteRecords(from: .distantPast, to: Date().addingTimeInterval(-3_600))
    try writer.markPurgePending()
    _ = try writer.finishPendingPurge()
    _ = try writer.scrubFreePagesOnceIfDue()
    _ = try history.open(history.folder)
    for request in historyRequests {
        let reply = try await ask(server, request)
        #expect(reply.code == nil && reply.text.contains("Birch"))
    }
}

@Test func aConnectionWithNothingRecordedDoesNotBringBackADeletedFolder() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = MCPServer(nothingRecordedIn: folder, activity: MCPActivity(dataDirectory: folder))
    let call = """
        {"jsonrpc":"2.0","id":1,"method":"tools/call",
        "params":{"name":"get_current_context"}}
        """
    _ = try await ask(server, call)
    #expect(try ClaudeStatusFile.read(in: folder) != nil)
    try FileManager.default.removeItem(at: folder)
    _ = try await ask(server, call)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
}

private let serverPaths = [
    "/v1/search?q=ledger", "/v1/timeline", "/v1/transcript", "/v1/digest?date=today", "/v1/apps",
    "/v1/activity", "/v1/searches", "/v1/speakers", "/v1/search/modes", "/v1/frames",
    "/v1/frame?id=1", "/v1/context", "/v1/recording",
]

private func fetch(
    _ port: UInt16,
    _ path: String,
    token: String,
    method: String = "GET",
    body: String? = nil
) async throws -> (status: Int, text: String) {
    var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)\(path)")))
    request.httpMethod = method
    request.httpBody = body.map { Data($0.utf8) }
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
    return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
}

@Test(arguments: HistoryChange.allCases)
func theLocalServerStopsAnsweringOnceItsHistoryChanges(change: HistoryChange) async throws {
    let history = try MovableHistory(linked: change == .relinked)
    defer { history.remove() }
    let server = HTTPServer(
        queries: try history.queries(),
        dataDirectory: history.folder,
        claudeHidden: ShareFilter()
    )
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let token = try ServerToken(dataDirectory: history.folder).loadOrCreate()
    let before = try await fetch(port, serverPaths[0], token: token)
    try #require(before.status == 200 && before.text.contains("Garden"))

    try history.apply(change)
    if change == .replaced || change == .relinked {
        try Data(token.utf8).write(to: ServerToken(dataDirectory: history.folder).fileURL)
    }
    for path in serverPaths {
        let reply = try await fetch(port, path, token: token)
        #expect(reply.status == 503 && reply.text.contains("history_moved"), "\(path)")
    }
    for request in historyRequests {
        let reply = try await fetch(port, "/mcp", token: token, method: "POST", body: request)
        #expect(reply.status == 503 && !reply.text.contains("Garden"))
    }
    let pause = try await fetch(
        port,
        "/v1/control",
        token: token,
        method: "POST",
        body: #"{"paused":true}"#
    )
    #expect(pause.status == 503)
    var foreign = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/v1/apps")))
    foreign.setValue("https://example.com", forHTTPHeaderField: "Origin")
    let (_, refused) = try await URLSession(configuration: .ephemeral).data(for: foreign)
    #expect((refused as? HTTPURLResponse)?.statusCode == 403)
    let control = RecordingControl(dataDirectory: history.folder).fileURL.path
    #expect(!FileManager.default.fileExists(atPath: control))
    await #expect(throws: HistoryMoved.self) { try await server.start(port: 0) }
    if change == .deleted || change == .moved {
        #expect(!FileManager.default.fileExists(atPath: history.folder.path))
    }
}

@Test func theLocalServerWithholdsASearchItsHistoryLeftBehind() async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    let server = HTTPServer(
        queries: try history.queries { try history.apply(.replaced) },
        dataDirectory: history.folder,
        claudeHidden: ShareFilter()
    )
    let port = try await server.start(port: 0)
    defer { server.stop() }
    let token = try ServerToken(dataDirectory: history.folder).loadOrCreate()
    let reply = try await fetch(port, serverPaths[0], token: token)
    #expect(reply.status == 503 && !reply.text.contains("Garden"))
}

@Test(arguments: [false, true])
func theRemoteLinkSaysItsHistoryChanged(duringTheRequest: Bool) async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    let (pairing, token) = RemotePairing.create(fullImages: false)
    let armed = VisualLocks(false)
    let queries = try history.queries {
        if armed.value { try history.apply(.replaced) }
    }
    let watch = try #require(DatabaseFileWatch(dataDirectory: history.folder))
    let remote = RemoteMCP(
        queries: queries,
        pairing: pairing,
        available: { watch.isStillThere() },
        publicHost: { "mac.example" }
    )
    var request = HTTPRequest(
        method: "POST",
        path: "/mcp",
        headers: [
            "host": "mac.example", "authorization": "Bearer \(token)",
            "content-type": "application/json",
        ]
    )
    request.body = Data(historyRequests[0].utf8)
    let before = await remote.respond(request)
    try #require(before.status == 200)
    try #require(String(decoding: before.body, as: UTF8.self).contains("Garden"))
    if duringTheRequest {
        armed.update { $0 = true }
    } else {
        try history.apply(.replaced)
    }
    for message in historyRequests {
        request.body = Data(message.utf8)
        let reply = await remote.respond(request)
        let text = String(decoding: reply.body, as: UTF8.self)
        #expect(reply.status == 503 && text.contains("then reconnect"))
        #expect(!text.contains("Garden") && !text.contains("Cedar"))
    }
    request.headers["authorization"] = "Bearer wrong"
    #expect(await remote.respond(request).status == 401)
}

@Test func sharingRulesReadFromAnotherHistoryAreNotKept() async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    let queries = try history.queries()
    let config = history.folder.appendingPathComponent(UserSettings.fileName)
    try FileManager.default.removeItem(at: config)
    try history.apply(.replaced)
    _ = try queries.refreshingClaudeFilter()
    try FileManager.default.removeItem(at: history.folder)
    try FileManager.default.moveItem(at: history.aside, to: history.folder)
    try history.save("Vault", app: "example.new", in: history.open(history.folder))
    let reply = try await ask(MCPServer(queries: queries), historyRequests[0])
    #expect(reply.text.contains("Vault"))
}

@Test func aPictureIsWithheldWhenItsHistoryMovesBeforeItIsSent() async throws {
    let fixture = try await VisualFixture.make()
    let aside = fixture.folder.appendingPathExtension("aside")
    defer {
        fixture.remove()
        try? FileManager.default.removeItem(at: aside)
    }
    let user = fixture.user
    let gate = VisualGate(
        trust: fixture.trust,
        origin: fixture.origin,
        locked: { false },
        limits: VisualFixture.limits,
        onEvent: { user.handle($0) },
        clock: { user.now.value },
        pause: { try await user.pause($0, limits: VisualFixture.limits) }
    )
    user.gate.update { $0 = gate }
    fixture.trust.access.update { $0 = .full(UUID()) }
    let connection = try gate.attest(
        VisualFixture.evidence(registration: fixture.registration, observedAt: user.now.value)
    ).get()
    let server = MCPServer(
        queries: fixture.queries(),
        activity: MCPActivity(
            dataDirectory: fixture.folder,
            now: {
                try? FileManager.default.moveItem(at: fixture.folder, to: aside)
                return Date()
            }
        ),
        visual: VisualChannel(gate: gate, connection: connection)
    )
    let reply = try await visualRPC(
        server,
        method: "tools/call",
        params: ["name": VisualTool.name, "arguments": ["at": fixture.at(2)]]
    )
    #expect(FileManager.default.fileExists(atPath: aside.path))
    #expect((reply.reply["error"] as? [String: Any])?["code"] as? Int == -32_603)
    #expect(MCPServer.releasedScreenAttempt(in: reply.raw) == nil)
    #expect(await user.eventually { $0.statuses.value.values.contains(.failed) })
    #expect(!user.statuses.value.values.contains(.delivered))
}

private func openFiles(of history: MovableHistory) -> [String] {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    return (0..<getdtablesize()).compactMap { descriptor in
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        let path = String(cString: buffer)
        return path.contains(history.root.lastPathComponent) ? path : nil
    }
}

private func waitUntilClosed(_ held: HeldHistory) async throws {
    let deadline = ContinuousClock.now + .seconds(60)
    while held.isOpen, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(!held.isOpen)
}

extension MovableHistory {
    fileprivate func held(
        limit: TimeInterval = 0.02,
        reopen: (@Sendable () throws -> RecallQueries?)? = nil
    ) throws -> HeldHistory {
        HeldHistory(try queries(), limit: limit, reopen: reopen ?? { try queries() })
    }
}

@Test func aQuietConnectionClosesItsHistoryAndOpensItForTheNextQuestion() async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    let held = try history.held()
    let server = MCPServer(
        holding: held,
        activity: MCPActivity(dataDirectory: history.folder)
    )
    for request in historyRequests {
        try await waitUntilClosed(held)
        #expect(openFiles(of: history).isEmpty)
        let reply = try await ask(server, request)
        #expect(reply.code == nil && reply.text.contains("Garden"))
    }
    #expect(history.hasStatus)
}

@Test(arguments: HistoryChange.allCases, [false, true])
func aHistoryThatChangesWhileItIsClosedIsNotAnswered(
    change: HistoryChange,
    whileOpening: Bool
) async throws {
    let history = try MovableHistory(linked: change == .relinked)
    defer { history.remove() }
    let held = try history.held {
        if whileOpening { try history.apply(change) }
        let files = FileManager.default
        guard files.fileExists(atPath: history.folder.path) else { return nil }
        return try history.queries()
    }
    let server = MCPServer(holding: held, activity: MCPActivity(dataDirectory: history.folder))
    try await waitUntilClosed(held)
    if !whileOpening { try history.apply(change) }
    expectMoved(try await ask(server, historyRequests[0]), "\(change)")
    #expect(!held.isOpen)
    #expect(!history.hasStatus)
    if change == .deleted || change == .moved {
        #expect(!FileManager.default.fileExists(atPath: history.folder.path))
    }
}

@Test(arguments: HistoryChange.allCases)
func aHistoryThatChangesWhileOpeningFailsIsCalledMoved(change: HistoryChange) async throws {
    let history = try MovableHistory(linked: change == .relinked)
    defer { history.remove() }
    let held = try history.held {
        try history.apply(change)
        throw StorageError.wrongKey
    }
    try await waitUntilClosed(held)
    expectMoved(try await ask(MCPServer(holding: held), historyRequests[0]), "\(change)")
}

@Test func theSameHistoryBackInPlaceOpensAgain() async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    let held = try history.held()
    let server = MCPServer(holding: held)
    try await waitUntilClosed(held)
    try history.apply(.moved)
    expectMoved(try await ask(server, historyRequests[0]), "moved")
    try FileManager.default.moveItem(at: history.aside, to: history.folder)
    #expect(try await ask(server, historyRequests[0]).text.contains("Garden"))
}

@Test func whatWasHiddenOrDeletedWhileTheHistoryWasClosedIsNotShown() async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    try history.save("Vault", app: "example.vault", in: history.open(history.folder))
    try history.save("Cedar", app: "example.cedar", in: history.open(history.folder))
    let held = try history.held()
    let server = MCPServer(holding: held)
    let before = try await ask(server, historyRequests[0]).text
    try #require(before.contains("Vault") && before.contains("Cedar"))

    try await waitUntilClosed(held)
    try history.hide("example.vault", in: history.folder)
    let hidden = try await ask(server, historyRequests[0]).text
    #expect(!hidden.contains("Vault") && hidden.contains("Cedar"))

    try await waitUntilClosed(held)
    try FileManager.default.removeItem(
        at: history.folder.appendingPathComponent(UserSettings.fileName)
    )
    let kept = try await ask(server, historyRequests[0]).text
    #expect(!kept.contains("Vault") && kept.contains("Cedar"))

    try await waitUntilClosed(held)
    _ = try history.open(history.folder).deleteRecords(from: .distantPast, to: Date())
    let deleted = try await ask(server, historyRequests[0])
    #expect(deleted.code == nil)
    #expect(!deleted.text.contains("Garden") && !deleted.text.contains("Cedar"))
}

@Test func rulesFromTheStartStayWhenTheSettingsAreGoneBeforeTheFirstQuestion() async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    try history.save("Vault", app: "example.vault", in: history.open(history.folder))
    let hidden = ShareFilter(bundleIDs: ["example.vault"])
    let held = HeldHistory(try history.queries().hiding(hidden), limit: 0.02) {
        try history.queries()
    }
    try await waitUntilClosed(held)
    try FileManager.default.removeItem(
        at: history.folder.appendingPathComponent(UserSettings.fileName)
    )
    let reply = try await ask(MCPServer(holding: held), historyRequests[0]).text
    #expect(reply.contains("Garden") && !reply.contains("Vault"))
}

@Test func aHistoryInUseIsNeverClosed() async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    let held = try history.held()
    let queries = try held.take().get()
    _ = try held.take().get()
    held.putBack()
    try await Task.sleep(for: .milliseconds(200))
    #expect(held.isOpen)
    #expect(try queries.database.moments.moments(from: .distantPast, to: Date()).count == 1)
    held.putBack()
    try await waitUntilClosed(held)
}

@Test(arguments: [
    #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
    #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
    #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
    #"{"jsonrpc":"2.0","id":1,"method":"prompts/list"}"#,
])
func whatNeedsNoHistoryDoesNotOpenIt(request: String) async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    let held = try history.held(limit: 0.02) {
        Issue.record("opened")
        return nil
    }
    let server = MCPServer(holding: held)
    try await waitUntilClosed(held)
    #expect(try await ask(server, request).code == nil)
    #expect(!held.isOpen)
}

@Test(arguments: [
    (StorageError.unknownSchemaVersion(99), "newer format"),
    (.lockWaitTimedOut(path: "/private/place", seconds: 10), "Ask again in a minute"),
    (.sqlite(code: 5, message: "busy"), "Ask again in a minute"),
    (.wrongKey, "could not open"),
])
func aHistoryThatDoesNotOpenSaysWhyAndIsTriedAgain(error: StorageError, says: String) async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    let fails = VisualLocks(true)
    let held = try history.held {
        if fails.value { throw error }
        return try history.queries()
    }
    let server = MCPServer(holding: held)
    try await waitUntilClosed(held)
    let refused = try await ask(server, historyRequests[0])
    #expect(refused.code == -32_603 && refused.text.contains(says))
    #expect(!refused.text.contains("Garden") && !refused.text.contains("/private/place"))
    fails.update { $0 = false }
    #expect(try await ask(server, historyRequests[0]).text.contains("Garden"))
}

@Test func theSearchModelsProcessEndsWithTheHistory() async throws {
    let history = try MovableHistory()
    defer { history.remove() }
    let script = history.root.appendingPathComponent("worker.sh")
    try "#!/bin/sh\nwhile IFS= read -r line; do echo '{\"ready\":true,\"model\":\"fake\"}'; done\n"
        .write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755],
        ofItemAtPath: script.path
    )
    func start() async throws -> (HeldHistory, Int32) {
        let engine = WorkerEmbeddingEngine(
            modelID: "fake",
            dimensions: 2,
            maxCharacters: 200,
            launch: EmbeddingWorkerLaunch(executable: script)
        )
        try await engine.prepare()
        let worker = try #require(await engine.workerProcessIdentifier)
        var queries = try history.queries()
        queries.searcher = ServiceSearch(database: queries.database, engine: engine)
        return (HeldHistory(queries, limit: 0.02) { nil }, worker)
    }
    let (held, worker) = try await start()
    try await waitUntilClosed(held)
    let deadline = ContinuousClock.now + .seconds(60)
    while kill(worker, 0) == 0, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(kill(worker, 0) != 0)
}
