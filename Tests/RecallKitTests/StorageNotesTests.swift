import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

private func temporaryDataFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-storage-notes-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Test func statusSaysNothingExtraWhenStorageIsSettled() throws {
    let folder = try temporaryDataFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(StorageNotes.lines(in: folder, purgePending: false).isEmpty)
}

@Test func statusSaysAScrubIsStillPending() throws {
    let folder = try temporaryDataFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let lines = StorageNotes.lines(in: folder, purgePending: true)
    #expect(lines.count == 1)
    #expect(lines.first?.hasPrefix("Scrub pending: ") == true)
}

@Test func statusSaysMediaWaitsForItsRowAndWhenMediaWasLost() throws {
    let folder = try temporaryDataFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let path = try files.write(Data("a".utf8), kind: .audio, startedAt: now, fileExtension: "m4a")
    try PendingMediaRows.keep(
        .audio(AudioSegment(stream: .mic, file: path, startedAt: now, endedAt: now, bytes: 1)),
        in: files
    )
    MediaLossLog(dataDirectory: folder).record(2, at: now)

    let lines = StorageNotes.lines(in: folder, purgePending: false)

    #expect(lines.count == 2)
    #expect(lines.first?.hasPrefix("Media waiting: 1 recording saved to disk") == true)
    #expect(lines.last?.hasPrefix("Media lost:    2 recordings could not be added") == true)
}
