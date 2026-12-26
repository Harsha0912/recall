import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private struct ContextNoteRig {
    let folder = temporaryFolder("recall-context-note")
    let queries: RecallQueries
    let now = Date()

    init() throws {
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        for (title, app, age) in [
            ("Ledger page", "Vault", 120.0), ("Garden page", "Notes", 60.0),
        ] {
            try database.moments.insert(
                Moment(
                    timestamp: now.addingTimeInterval(-age),
                    appName: app,
                    bundleID: "com.example.\(app)",
                    windowTitle: title,
                    text: "words on screen",
                    source: .accessibility
                )
            )
        }
        queries = RecallQueries(
            database: database,
            searcher: KeywordSearch(database: database),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
    }

    func save(settings: String) throws {
        try Data(settings.utf8).write(
            to: folder.appendingPathComponent(UserSettings.fileName),
            options: .atomic
        )
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func aCopiedContextNoteLeavesOutAHiddenApp() throws {
    let rig = try ContextNoteRig()
    defer { rig.remove() }
    let open = try rig.queries.contextToCopy(using: ClaudeSharing())
    #expect(open.contains("Ledger page"))
    #expect(open.contains("Garden page"))

    try rig.save(settings: #"{"claudeHiddenBundleIDs":["com.example.Vault"]}"#)

    let note = try rig.queries.contextToCopy(using: ClaudeSharing())
    #expect(note.contains("Garden page"))
    #expect(!note.contains("Ledger"))
    #expect(!note.contains("Vault"))
}

@Test func anOldScreenTextSettingPutsNoScreenTextInTheContextNote() throws {
    let rig = try ContextNoteRig()
    defer { rig.remove() }
    try rig.save(settings: #"{"claudeScreenText":true}"#)

    let note = try rig.queries.currentContext(QueryParameters([:], now: rig.now))

    #expect(note.contains("Garden page"))
    #expect(!note.contains("words on screen"))
}
