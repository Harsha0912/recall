import Foundation
import RecallCore
import RecallServer
import RecallStorage
import Testing
import os

@testable import RecallCLI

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

@Test func openingAQuietHistoryAgainDoesNotAskForItsKeyAgain() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-quiet-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keys = CountingKeys()
    try RecallDatabase.open(in: folder, keyStore: keys).moments.insert(
        Moment(
            timestamp: Date().addingTimeInterval(-300),
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Garden",
            text: "ledger Garden",
            source: .accessibility,
            updatedAt: Date()
        )
    )
    let before = keys.count
    let held = try #require(
        try ServerSetup.heldHistory(dataDirectory: folder, keyStore: keys, limit: 0.02)
    )
    let server = MCPServer(holding: held)
    let question = Data(
        #"{"jsonrpc":"2.0","id":1,"method":"prompts/get","params":{"name":"now"}}"#.utf8
    )
    for _ in 0..<2 {
        let deadline = ContinuousClock.now + .seconds(60)
        while held.isOpen, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!held.isOpen)
        let reply = try #require(await server.handle(question))
        #expect(String(decoding: reply, as: UTF8.self).contains("Garden"))
    }
    #expect(keys.count == before + 1)
}
