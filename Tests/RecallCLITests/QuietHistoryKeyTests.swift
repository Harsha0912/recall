import Foundation
import RecallCore
import RecallKit
import RecallServer
import Testing
import os

@testable import RecallCLI
@testable import RecallStorage

private final class CountingKeys: KeyStore, Sendable {
    private let key = DatabaseKey.random()
    private let reads = OSAllocatedUnfairLock(initialState: 0)

    var count: Int { reads.withLock { $0 } }

    func readKey(named name: KeyName) throws -> Data? {
        reads.withLock { $0 += 1 }
        return key
    }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

private struct QuietHelper {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-quiet-\(UUID().uuidString)")
    let keys = CountingKeys()
    let held: HeldHistory
    let server: MCPServer

    var settings: URL { folder.appendingPathComponent(UserSettings.fileName) }

    init() throws {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        for (title, app) in [("Garden", "example.notes"), ("Vault", "example.vault")] {
            try database.moments.insert(
                Moment(
                    timestamp: Date().addingTimeInterval(-300),
                    appName: "Notes",
                    bundleID: app,
                    windowTitle: title,
                    text: "ledger \(title)",
                    source: .accessibility,
                    updatedAt: Date()
                )
            )
        }
        held = try #require(
            try ServerSetup.heldHistory(dataDirectory: folder, keyStore: keys, limit: 0.02)
        )
        server = MCPServer(holding: held)
    }

    func waitUntilClosed() async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while held.isOpen, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!held.isOpen)
    }

    func ask() async throws -> String {
        let question = """
            {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search",
            "arguments":{"q":"ledger","mode":"keyword","limit":10}}}
            """
        return String(
            decoding: try #require(await server.handle(Data(question.utf8))),
            as: UTF8.self
        )
    }

    func setVersion(_ version: Int) throws {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        try database.database.execute("PRAGMA user_version = \(version)")
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}

@Test func openingAQuietHistoryAgainDoesNotAskForItsKeyAgain() async throws {
    let helper = try QuietHelper()
    defer { helper.remove() }
    let before = helper.keys.count
    for _ in 0..<2 {
        try await helper.waitUntilClosed()
        #expect(try await helper.ask().contains("Garden"))
    }
    #expect(helper.keys.count == before)
}

@Test func aQuietHelperFollowsTheHideRulesThroughEveryChange() async throws {
    let helper = try QuietHelper()
    defer { helper.remove() }
    #expect(try await helper.ask().contains("Vault"))

    try await helper.waitUntilClosed()
    try Data(#"{"claudeHiddenBundleIDs":["example.vault"]}"#.utf8).write(to: helper.settings)
    let hidden = try await helper.ask()
    #expect(hidden.contains("Garden") && !hidden.contains("Vault"))

    try await helper.waitUntilClosed()
    try FileManager.default.removeItem(at: helper.settings)
    let kept = try await helper.ask()
    #expect(kept.contains("Garden") && !kept.contains("Vault"))

    try await helper.waitUntilClosed()
    try Data("{".utf8).write(to: helper.settings)
    let damaged = try await helper.ask()
    #expect(damaged.contains("settings"))
    #expect(!damaged.contains("Garden") && !damaged.contains("Vault"))
}

@Test(.timeLimit(.minutes(2)))
func aQuestionBehindAnUpgradeGivesUpAndIsTriedAgain() async throws {
    let helper = try QuietHelper()
    defer { helper.remove() }
    try await helper.waitUntilClosed()
    let lock = try #require(try ProcessLock.schema.take(in: helper.folder))
    DispatchQueue.global().asyncAfter(deadline: .now() + 60) { lock.release() }
    #expect(try await helper.ask().contains("Ask again in a minute"))
    lock.release()
    #expect(try await helper.ask().contains("Garden"))
}

@Test(arguments: [(-1, "could not open"), (1, "newer format")])
func aQuietHelperNeverChangesTheLayout(step: Int, says: String) async throws {
    let helper = try QuietHelper()
    defer { helper.remove() }
    try await helper.waitUntilClosed()
    try helper.setVersion(Schema.latestVersion + step)
    let reply = try await helper.ask()
    #expect(reply.contains(says) && !reply.contains("Garden"))
    let files = try FileManager.default.contentsOfDirectory(atPath: helper.folder.path)
    #expect(!files.contains { $0.contains(DatabaseUpgrade.backupInfix) })
}

@Test func aFolderDeletedWhileTheHistoryWasClosedDoesNotComeBack() async throws {
    let helper = try QuietHelper()
    defer { helper.remove() }
    try await helper.waitUntilClosed()
    try FileManager.default.removeItem(at: helper.folder)
    #expect(try await helper.ask().contains("then reconnect"))
    #expect(!FileManager.default.fileExists(atPath: helper.folder.path))
}
