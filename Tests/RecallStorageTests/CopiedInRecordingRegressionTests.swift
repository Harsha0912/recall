import Foundation
import Testing

@testable import RecallStorage

@Test func aCleanupKeepsAnOldRecordingThatWasCopiedInWithoutItsDates() throws {
    let folder = try makeTemporaryFolder("storage-copied-in")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let now = Date()
    try HistoryStart.mark(database.fileURL, at: now - 3_600)
    let media = MediaFolder(dataDirectory: folder)
    func leave(from date: Date) throws -> URL {
        let path = media.newRelativePath(kind: .audio, date: date, fileExtension: "m4a")
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("made up".utf8).write(to: file)
        return file
    }
    let old = try leave(from: Date(timeIntervalSince1970: 1_588_680_000))
    let leftover = try leave(from: now)

    let report = try MediaSweep(
        database: database,
        mediaFolder: media,
        playbackFolder: folder.appendingPathComponent("playback")
    ).run(now: now + 3_600)

    #expect(FileManager.default.fileExists(atPath: old.path))
    #expect(!FileManager.default.fileExists(atPath: leftover.path))
    #expect(report.removed == 1)
}
