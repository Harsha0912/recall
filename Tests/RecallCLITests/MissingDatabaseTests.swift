import Foundation
import RecallKit
import Testing

@testable import RecallCLI

@Test func aMissingDatabaseBesideABackupIsNotCalledANewInstall() throws {
    let folder = FileManager.default.temporaryDirectory.appending(
        path: "recall-missing-\(UUID().uuidString)"
    )
    #expect(MissingHistory.line(in: folder) == "No recordings yet.")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(MissingHistory.line(in: folder) == "No recordings yet.")
    let backup = folder.appending(path: "recall.db-backup-20261201-120000")
    try Data("copy".utf8).write(to: backup)
    #expect(
        MissingHistory.line(in: folder)
            == "The main database is missing. Local backup files remain."
    )
    let missing = MissingHistory(in: folder)
    #expect(missing.moments == "unknown" && !missing.advice.contains("Start Recall.app"))
    let error = #expect(throws: (any Error).self) {
        _ = try ServerSetup.queries(dataDirectory: folder)
    }
    let words = String(describing: try #require(error))
    #expect(words.contains("The main database is missing.") && !words.contains("capture --once"))
    try FileManager.default.removeItem(at: backup)
    #expect(MissingHistory(in: folder).advice.contains("Start Recall.app"))
    for trace in [
        "full-backup.json", "full-backup-source.json", "restore-unfinished.json", "backup-staging",
        "full-backup-left", "google-drive-kept", "google-drive-forget",
        "google-drive-on",
    ] {
        let file = folder.appending(path: trace)
        try Data("{}".utf8).write(to: file)
        let unclear = MissingHistory(in: folder)
        #expect(unclear.line == "No Recall database found.", "\(trace)")
        #expect(unclear.moments == "unknown" && !unclear.advice.contains("Start Recall.app"))
        #expect(unclear.advice.contains("let it finish first"))
        try FileManager.default.removeItem(at: file)
    }
    #expect(MissingHistory(in: folder) == .nothingRecorded)
}
