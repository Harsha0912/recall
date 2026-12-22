import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private struct HidingEngine: EmbeddingEngine {
    let base = HashingEmbeddingEngine()
    let folder: URL
    var modelID: String { base.modelID }
    var dimensions: Int { base.dimensions }
    var maxCharacters: Int { base.maxCharacters }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        try Data(#"{"claudeHiddenBundleIDs":["com.example.Vault"]}"#.utf8)
            .write(to: folder.appendingPathComponent(UserSettings.fileName))
        return try await base.embed(texts, as: purpose)
    }
}

private struct ReplacingEngine: EmbeddingEngine {
    let base = HashingEmbeddingEngine()
    let folder: URL
    var modelID: String { base.modelID }
    var dimensions: Int { base.dimensions }
    var maxCharacters: Int { base.maxCharacters }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        let files = FileManager.default
        let aside = folder.appendingPathExtension("aside")
        if !files.fileExists(atPath: aside.path) {
            try files.moveItem(at: folder, to: aside)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        return try await base.embed(texts, as: purpose)
    }
}

private func history(in folder: URL) throws -> RecallDatabase {
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    for title in ["Garden", "Vault"] {
        try database.moments.insert(
            Moment(
                timestamp: Date().addingTimeInterval(-300),
                appName: title,
                bundleID: "com.example.\(title)",
                windowTitle: title,
                text: "ledger \(title)",
                source: .accessibility
            )
        )
    }
    return database
}

@Test(arguments: [true, false])
func aHideRuleAddedDuringTheModelWaitAppliesToSharedAnswers(shared: Bool) async throws {
    let folder = temporaryFolder()
    let database = try history(in: folder)
    let own = RecallQueries(
        database: database,
        searcher: ServiceSearch(database: database, engine: HidingEngine(folder: folder)),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let queries = shared ? try own.refreshingClaudeFilter() : own

    let reply = try await queries.search(QueryParameters(["q": "ledger"]))

    #expect(Set(reply.results.map(\.app)) == (shared ? ["Garden"] : ["Garden", "Vault"]))
}

@Test func aHideRuleAddedDuringTheModelWaitAppliesToRecallSearch() async throws {
    let folder = temporaryFolder()
    let database = try history(in: folder)

    let answer = try await database.searchForClaude(
        SearchRequest(query: "ledger"),
        in: folder,
        engine: HidingEngine(folder: folder),
        unavailableReason: "Off."
    )

    #expect(answer.items.count == 1)
    #expect(answer.items.first?.snippet.contains("Garden") == true)
}

@Test func recallSearchKeepsItsHideRulesWhenItsFolderIsReplaced() async throws {
    let folder = temporaryFolder()
    let database = try history(in: folder).hiding(ShareFilter(bundleIDs: ["com.example.Vault"]))

    let answer = try await database.searchForClaude(
        SearchRequest(query: "ledger"),
        in: folder,
        engine: ReplacingEngine(folder: folder),
        unavailableReason: "Off."
    )

    #expect(!database.isInPlace)
    #expect(answer.items.count == 1)
    #expect(answer.items.first?.snippet.contains("Garden") == true)
}
