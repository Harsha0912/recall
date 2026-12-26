import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing
import os

@testable import RecallServer

private struct QuietHistory: Sendable {
    let root = temporaryFolder("recall-quiet")
    let folder: URL
    let database: RecallDatabase
    let engine: WorkerEmbeddingEngine
    private let log: URL

    init() async throws {
        folder = root.appendingPathComponent("history")
        log = root.appendingPathComponent("launches.log")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("worker.sh")
        try """
        #!/bin/sh
        echo launch >> '\(log.path)'
        while IFS= read -r line; do
          case "$line" in
            *'"text"'*) echo '{"vector":[0.6,0.8]}' ;;
            *) echo '{"ready":true,"model":"quiet-model"}' ;;
          esac
        done
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: script.path
        )
        engine = WorkerEmbeddingEngine(
            modelID: "quiet-model",
            dimensions: 2,
            maxCharacters: 200,
            launch: EmbeddingWorkerLaunch(executable: script, requestTimeout: .seconds(300)),
            quietLimit: .milliseconds(20)
        )
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        try hide("example.old")
        for (title, app) in [("Garden", "example.notes"), ("Vault", "example.vault")] {
            try database.moments.insert(
                Moment(
                    timestamp: Date().addingTimeInterval(-300),
                    appName: title,
                    bundleID: app,
                    windowTitle: title,
                    text: "ledger \(title)",
                    source: .accessibility
                )
            )
        }
        let indexing = HashingEmbeddingEngine(modelID: "quiet-model", dimensions: 2)
        try await EmbeddingIndexer(database: database, engine: indexing).indexAll()
    }

    var server: MCPServer {
        MCPServer(
            queries: RecallQueries(
                database: database,
                searcher: ServiceSearch(database: database, engine: engine),
                control: RecordingControl(dataDirectory: folder),
                dataDirectory: folder
            )
        )
    }

    var launches: Int {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    func hide(_ bundleID: String) throws {
        try Data(#"{"claudeHiddenBundleIDs":["\#(bundleID)"]}"#.utf8)
            .write(to: folder.appendingPathComponent(UserSettings.fileName))
    }

    func waitUntilQuiet() async -> Bool {
        let end = ContinuousClock.now + .seconds(300)
        while ContinuousClock.now < end {
            if await engine.workerProcessIdentifier == nil { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private let question = """
    {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search",
    "arguments":{"q":"plants","mode":"meaning","limit":10}}}
    """.replacingOccurrences(of: "\n", with: "")

private func ask(_ server: MCPServer) async throws -> String {
    String(decoding: try #require(await server.handle(Data(question.utf8))), as: UTF8.self)
}

@Suite(.timeLimit(.minutes(10)))
struct QuietHelperTests {
    @Test func anAppHiddenDuringTheQuietTimeStaysHidden() async throws {
        let history = try await QuietHistory()
        defer { history.remove() }
        let server = history.server
        let before = try await ask(server)
        #expect(before.contains("Garden") && before.contains("Vault"))
        try #require(await history.waitUntilQuiet())

        try history.hide("example.vault")
        let after = try await ask(server)

        #expect(after.contains("Garden"))
        #expect(!after.contains("Vault"))
        #expect(history.launches == 2)
        await history.engine.stop()
    }

    @Test func aHistoryMovedDuringTheQuietTimeIsNotSearched() async throws {
        let history = try await QuietHistory()
        defer { history.remove() }
        let server = history.server
        #expect(try await ask(server).contains("Garden"))
        try #require(await history.waitUntilQuiet())

        try FileManager.default.moveItem(
            at: history.folder,
            to: history.root.appendingPathComponent("aside")
        )
        let after = try await ask(server)

        #expect(after.contains("then reconnect"))
        #expect(!after.contains("Garden"))
        #expect(history.launches == 1)
    }

    @Test func aHelperAskedToCloseDuringTheQuietTimeAnswersNothingMore() async throws {
        let history = try await QuietHistory()
        defer { history.remove() }
        let server = history.server
        let finished = OSAllocatedUnfairLock(initialState: 0)
        let drain = MCPDrain { finished.withLock { $0 += 1 } }
        var replies: [String] = []
        var input = [question]

        await MCPStdio.run(
            server,
            drain: drain,
            readLine: { input.popLast() },
            write: { replies.append(String(decoding: $0, as: UTF8.self)) }
        )
        try #require(await history.waitUntilQuiet())
        drain.stop(grace: 60)
        input = [question]
        await MCPStdio.run(
            server,
            drain: drain,
            readLine: { input.popLast() },
            write: { replies.append(String(decoding: $0, as: UTF8.self)) }
        )

        #expect(replies.count == 1 && replies[0].contains("Garden"))
        #expect(finished.withLock { $0 } == 1)
        #expect(history.launches == 1)
    }
}
