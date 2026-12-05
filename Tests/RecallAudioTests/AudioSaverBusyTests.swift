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

@Test func audioWhoseInsertStayedBusyIsAddedAtTheNextSweep() throws {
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
    saver.busyRetry = BusyRetry(attempts: 2)
    let startedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let chunk = AudioChunk(
        stream: .system,
        startedAt: startedAt,
        samples: TestAudio.syllables(seconds: 1)
    )

    try writer.database.execute("BEGIN IMMEDIATE")
    #expect(throws: StorageError.self) { try saver.save(chunk) }
    try writer.database.execute("COMMIT")

    let report = try MediaSweep(
        database: writer,
        mediaFolder: MediaFolder(dataDirectory: folder),
        playbackFolder: folder.appendingPathComponent("playback"),
        mediaFiles: mediaFiles
    ).run(now: Date().addingTimeInterval(3600))
    #expect(report.recovered == 1)
    #expect(report.removed == 0)
    let saved = try writer.audioSegments.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.stream) == [.system])
    #expect(saved.first?.startedAt == startedAt)
    let file = try #require(saved.first?.file)
    #expect(try mediaFiles.store().read(file).isEmpty == false)
}
