import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing
import os

@testable import RecallServer

private let vault = "com.example.Vault"

private struct SharedKey: KeyStore {
    let key = DatabaseKey.random()

    func readKey(named name: KeyName) throws -> Data? { key }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

private struct HidingKeyStore: KeyStore {
    let key: Data
    let folder: URL

    func readKey(named name: KeyName) throws -> Data? {
        try hide(vault, in: folder)
        return key
    }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

private struct SwappingSearch: SearchProviding {
    let database: RecallDatabase
    let swap: @Sendable () -> Void

    var supportedModes: [SearchMode] { [.keyword] }

    func reading(_ database: RecallDatabase) -> any SearchProviding {
        swap()
        return Self(database: database, swap: swap)
    }

    func search(_ request: SearchRequest) async throws -> SearchReply {
        try KeywordSearch(database: database).search(request)
    }
}

private func part(_ label: String, of value: Any) -> Any? {
    Mirror(reflecting: value).children.first { $0.label == label }?.value
}

private func hide(_ bundleID: String, in folder: URL) throws {
    try Data(#"{"claudeHiddenBundleIDs":["\#(bundleID)"]}"#.utf8).write(
        to: folder.appendingPathComponent(UserSettings.fileName),
        options: .atomic
    )
}

private func save(_ title: String, app: String, in database: RecallDatabase) throws {
    try database.moments.insert(
        Moment(
            timestamp: Date().addingTimeInterval(-60),
            appName: title,
            bundleID: app,
            windowTitle: title,
            text: "ledger \(title)",
            source: .accessibility,
            updatedAt: Date()
        )
    )
}

@Test func theAppsServerKeepsItsLaunchHideRulesWithoutASettingsFile() async throws {
    let folder = temporaryFolder("recall-launch-rules")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try save("Garden", app: "com.example.Notes", in: database)
    try save("Vault", app: vault, in: database)
    var config = RecallConfig(
        dataDirectory: folder,
        server: ServerSettings(enabled: false, port: 0)
    )
    config.claudeHidden = ShareFilter(bundleIDs: [vault])
    let server = LocalServer(
        context: CaptureContext(
            config: config,
            hardware: .heavy,
            database: database,
            mediaFiles: LazyMediaFiles { throw CocoaError(.featureUnsupported) }
        ),
        control: RecordingControl(dataDirectory: folder)
    )
    let http = try #require(part("server", of: server) as? HTTPServer)
    let claude = try #require(part("claude", of: http) as? RecallQueries)

    let reply = try await claude.refreshingClaudeFilter()
        .search(QueryParameters(["q": "ledger"]))

    let settings = folder.appendingPathComponent(UserSettings.fileName)
    #expect(!FileManager.default.fileExists(atPath: settings.path))
    #expect(reply.results.map(\.windowTitle) == ["Garden"])
}

@Test func aHideRuleSavedWhileTheHistoryOpensAppliesAtOnce() throws {
    let folder = temporaryFolder("recall-late-rule")
    defer { try? FileManager.default.removeItem(at: folder) }
    let shared = SharedKey()
    let written = try RecallDatabase.open(in: folder, keyStore: shared)
    try save("Garden", app: "com.example.Notes", in: written)
    try save("Vault", app: vault, in: written)

    let opened = try #require(
        try RecallDatabase.openForClaude(
            in: folder,
            keyStore: HidingKeyStore(key: shared.key, folder: folder)
        )
    )

    let titles = try opened.moments.moments(from: .distantPast, to: .distantFuture)
        .map(\.windowTitle)
    #expect(titles == ["Garden"])
}

@Test func copyContextRefusesAHistoryReplacedWhileItReads() throws {
    let root = temporaryFolder("recall-copy-swap")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("history")
    let aside = root.appendingPathComponent("aside")
    let shared = SharedKey()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let database = try RecallDatabase.open(in: folder, keyStore: shared)
    try save("Garden", app: "com.example.Notes", in: database)
    try hide("com.example.old", in: folder)
    let swaps = OSAllocatedUnfairLock(initialState: 0)
    let queries = RecallQueries(
        database: database,
        searcher: SwappingSearch(database: database) {
            let isFirst = swaps.withLock { count in
                count += 1
                return count == 1
            }
            guard isFirst else { return }
            do {
                try FileManager.default.moveItem(at: folder, to: aside)
                let other = try RecallDatabase.open(in: folder, keyStore: shared)
                try save("Cedar", app: "com.example.Notes", in: other)
            } catch {
                Issue.record(error)
            }
        },
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )

    #expect(throws: HistoryMoved.self) { try queries.contextToCopy(using: ClaudeSharing()) }
    #expect(swaps.withLock { $0 } > 0)
}
