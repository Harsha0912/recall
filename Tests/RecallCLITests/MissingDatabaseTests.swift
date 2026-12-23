import Foundation
import Testing

@testable import RecallCLI

@Test func aMissingDatabaseBesideItsBackupIsNotCalledANewInstall() throws {
    let folder = FileManager.default.temporaryDirectory.appending(
        path: "recall-missing-\(UUID().uuidString)"
    )
    #expect(MissingDatabase.line(in: folder) == "No recordings yet.")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(MissingDatabase.line(in: folder) == "No recordings yet.")
    let backup = folder.appending(path: "recall.db-backup-20261201-120000")
    try Data("copy".utf8).write(to: backup)
    #expect(
        MissingDatabase.line(in: folder)
            == "The main database is missing. Local backup files remain."
    )
    let missing = MissingDatabase(in: folder)
    #expect(missing.moments == "unknown" && !missing.advice.contains("Start Recall.app"))
    let error = #expect(throws: (any Error).self) {
        _ = try ServerSetup.queries(dataDirectory: folder)
    }
    let words = String(describing: try #require(error))
    #expect(words.contains("The main database is missing.") && !words.contains("capture --once"))
    try FileManager.default.removeItem(at: backup)
    #expect(MissingDatabase(in: folder).advice.contains("Start Recall.app"))
}
