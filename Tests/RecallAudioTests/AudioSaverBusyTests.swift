import Foundation
import RecallCore
import Testing

@testable import RecallAudio
@testable import RecallStorage

@Test func aBusyDatabaseKeepsTheAudioFileAndTriesAgain() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-audio-tests", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let keyStore = InMemoryKeyStore()
    let url = folder.appendingPathComponent("recall.db")
    let database = try RecallDatabase(databaseURL: url, keyStore: keyStore)
    let writer = try RecallDatabase(databaseURL: url, keyStore: keyStore)
    database.database.setBusyTimeout(milliseconds: 0)
    let key = DatabaseKey.random()
    let mediaFiles = LazyMediaFiles {
        try EncryptedFileStore(
            dataDirectory: folder,
            key: key,
            playbackFolder: folder.appendingPathComponent("playback")
        )
    }
    var saver = AudioSegmentSaver(
        database: database,
        mediaFiles: mediaFiles,
        workFolder: folder.appendingPathComponent("work")
    )
    let chunk = AudioChunk(
        stream: .system,
        startedAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
        samples: TestAudio.syllables(seconds: 1)
    )

    try writer.database.execute("BEGIN IMMEDIATE")
    saver.busyRetry = BusyRetry(attempts: 2)
    #expect(throws: StorageError.self) { try saver.save(chunk) }
    let kept = try FileManager.default.subpathsOfDirectory(
        atPath: folder.appendingPathComponent(MediaFolder.folderName).path
    ).filter { $0.contains(".m4a") }
    #expect(kept.count == 1)

    saver.busyRetry = BusyRetry(attempts: 2) { try? writer.database.execute("COMMIT") }
    let saved = try saver.save(chunk)
    #expect(saved.id != nil)
}
