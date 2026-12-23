import Foundation
import Testing

@testable import RecallCLI
@testable import RecallStorage

@Test func thePromptHookLeavesAnOlderDatabaseAsItIs() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-hook-old-database-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(RecallDatabase.fileName)
    let key = DatabaseKey.random()
    try Schema.migrate(
        try Database(url: file, key: key),
        steps: Array(Schema.migrations.prefix(4))
    )
    func version() throws -> Int { try Schema.version(of: try Database(url: file, key: key)) }
    let before = try version()
    try #require(before > 0 && before < Schema.latestVersion)

    #expect(throws: (any Error).self) {
        try PromptSubmitHookCommand.keywordHits(
            ["ledger"],
            dataDirectory: folder,
            keyStore: InMemoryKeyStore(key: key)
        )
    }

    #expect(DatabaseUpgrade.backups(in: folder).isEmpty)
    #expect(try version() == before)
}
