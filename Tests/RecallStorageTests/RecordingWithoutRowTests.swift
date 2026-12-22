import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private struct Rig {
    let root: URL
    let folder: URL
    let keys = InMemoryKeyStore()
    let fileKey = DatabaseKey.random()
    let now = Date()

    init() throws {
        root = try makeTemporaryFolder("recording-without-row")
        folder = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func open(_ folder: URL, startedAt start: Date? = nil) throws -> RecallDatabase {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        try HistoryStart.mark(
            database.fileURL,
            at: start ?? Date(timeIntervalSince1970: 1_600_000_000)
        )
        return database
    }

    func files(in folder: URL) throws -> EncryptedFileStore {
        try EncryptedFileStore(
            dataDirectory: folder,
            key: fileKey,
            playbackFolder: root.appendingPathComponent("playback")
        )
    }

    func write(_ folder: URL, age: TimeInterval = 3_600) throws -> AudioSegment {
        let path = try files(in: folder).write(
            Data(repeating: 7, count: 4_000),
            kind: .audio,
            startedAt: now,
            fileExtension: "m4a"
        )
        let url = folder.appendingPathComponent(path)
        let bytes = try EncryptedFileStore.size(of: url)
        try setAge(url, age)
        return AudioSegment(stream: .mic, file: path, startedAt: now, endedAt: now, bytes: bytes)
    }

    func setAge(_ url: URL, _ age: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-age)],
            ofItemAtPath: url.path
        )
    }

    func sweep(_ database: RecallDatabase, in folder: URL) throws -> MediaSweepReport {
        let files = try files(in: folder)
        return try MediaSweep(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: folder),
            playbackFolder: root.appendingPathComponent("playback"),
            mediaFiles: LazyMediaFiles { files }
        ).run(now: now)
    }

    func logged(in folder: URL) -> Int { MediaLossLog(dataDirectory: folder).entries().count }

    func exists(_ path: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path)
    }
}

@Test func aGoodRecordingWhoseRowWasLostWithTheJournalIsCountedAsLost() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let database = try rig.open(rig.folder)
    let first = try rig.write(rig.folder)
    _ = try database.audioSegments.insert(first)
    let name = "\(RecallDatabase.fileName)-wal"
    let before = try EncryptedFileStore.size(of: rig.folder.appendingPathComponent(name))
    let second = try rig.write(rig.folder)
    _ = try database.audioSegments.insert(second)

    let after = rig.root.appendingPathComponent("after", isDirectory: true)
    try FileManager.default.copyItem(at: rig.folder, to: after)
    let journal = try FileHandle(forWritingTo: after.appendingPathComponent(name))
    try #require(try journal.seekToEnd() > UInt64(before))
    try journal.truncate(atOffset: UInt64(before))
    try journal.close()
    let shared = after.appendingPathComponent("\(RecallDatabase.fileName)-shm")
    try FileManager.default.removeItem(at: shared)
    for segment in [first, second] {
        try rig.setAge(after.appendingPathComponent(segment.file), 3_600)
    }
    let reopened = try rig.open(after)
    try #require(try reopened.mediaFilePaths() == [first.file])

    let report = try rig.sweep(reopened, in: after)

    #expect(rig.exists(first.file, in: after))
    #expect(!rig.exists(second.file, in: after))
    #expect(report.lost == 1)
    #expect(rig.logged(in: after) == 1)
}

@Test func aRecordingWithoutARowIsCountedOnceAndOnlyWhenItIsRemoved() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let database = try rig.open(rig.folder)
    let segment = try rig.write(rig.folder, age: 60)
    UnsavedMedia.settle(segment.file)

    #expect(try rig.sweep(database, in: rig.folder).lost == 0)
    #expect(rig.exists(segment.file, in: rig.folder))
    #expect(rig.logged(in: rig.folder) == 0)

    try rig.setAge(rig.folder.appendingPathComponent(segment.file), 3_600)
    #expect(try rig.sweep(database, in: rig.folder).lost == 1)
    #expect(try rig.sweep(database, in: rig.folder).lost == 0)
    #expect(!rig.exists(segment.file, in: rig.folder))
    #expect(rig.logged(in: rig.folder) == 1)
}

@Test(arguments: [10, 100, 4_000])
func aCutOffRecordingWhoseNoteWasGivenUpIsCountedOnceWhenItIsRemoved(length: UInt64) throws {
    let rig = try Rig()
    defer { rig.remove() }
    let database = try rig.open(rig.folder)
    let segment = try rig.write(rig.folder)
    try PendingMediaRows.keep(.audio(segment), in: rig.files(in: rig.folder))
    let url = rig.folder.appendingPathComponent(segment.file)
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: length)
    try handle.close()
    try rig.setAge(url, 60)

    #expect(try rig.sweep(database, in: rig.folder).lost == 0)
    #expect(rig.exists(segment.file, in: rig.folder))
    try rig.setAge(url, 3_600)
    #expect(try rig.sweep(database, in: rig.folder).lost == 1)
    #expect(try rig.sweep(database, in: rig.folder).lost == 0)

    #expect(!rig.exists(segment.file, in: rig.folder))
    #expect(rig.logged(in: rig.folder) == 1)
}

@Test func aGoodRecordingWhoseNoteCouldNotBeWrittenIsCountedOnce() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let database = try rig.open(rig.folder)
    let segment = try rig.write(rig.folder)
    let note = rig.folder.appendingPathComponent(PendingMediaRows.sidecarPath(for: segment.file))
    try FileManager.default.createDirectory(at: note, withIntermediateDirectories: true)

    let files = try rig.files(in: rig.folder)
    #expect(!PendingMediaRows.keepOrRecordLoss(.audio(segment), in: files))
    #expect(rig.logged(in: rig.folder) == 0)
    try FileManager.default.removeItem(at: note)

    #expect(try rig.sweep(database, in: rig.folder).lost == 1)
    #expect(rig.logged(in: rig.folder) == 1)
}

@Test func aSweepDuringADeleteLeavesItsRecordingsAloneAndCountsNothing() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let database = try rig.open(rig.folder)
    let segment = try rig.write(rig.folder)
    _ = try database.audioSegments.insert(segment)
    let first = MediaRemoval(in: rig.folder)
    let second = MediaRemoval(in: rig.folder)
    _ = try database.audioSegments.delete(from: .distantPast, to: .distantFuture)

    #expect(try rig.sweep(database, in: rig.folder) == MediaSweepReport())
    first.end()
    #expect(try rig.sweep(database, in: rig.folder) == MediaSweepReport())
    #expect(rig.exists(segment.file, in: rig.folder))
    try MediaFolder(dataDirectory: rig.folder).delete(segment.file)
    second.end()

    #expect(try rig.sweep(database, in: rig.folder) == MediaSweepReport())
    #expect(rig.logged(in: rig.folder) == 0)
}

@Test func aSweepStillRemovesWhatAnInterruptedDeleteLeft() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let database = try rig.open(rig.folder)
    let segment = try rig.write(rig.folder)
    _ = try database.audioSegments.insert(segment)
    do {
        let removal = MediaRemoval(in: rig.folder)
        _ = try database.audioSegments.delete(from: .distantPast, to: .distantFuture)
        removal.end()
    }

    #expect(try rig.sweep(database, in: rig.folder).removed == 1)
    #expect(!rig.exists(segment.file, in: rig.folder))
}

@Test func leftoversThatAreNotRecordingsAreRemovedWithoutCountingALoss() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let database = try rig.open(rig.folder)
    let segment = try rig.write(rig.folder)
    let day = rig.folder.appendingPathComponent(segment.file).deletingLastPathComponent()
    _ = try database.audioSegments.insert(segment)
    let playback = rig.root.appendingPathComponent("playback", isDirectory: true)
    try FileManager.default.createDirectory(at: playback, withIntermediateDirectories: true)
    let leftovers = [
        day.appendingPathComponent(".\(UUID().uuidString).partial"),
        day.appendingPathComponent("notes.txt"),
        playback.appendingPathComponent("old.m4a"),
    ]
    for url in leftovers {
        try Data("x".utf8).write(to: url)
        try rig.setAge(url, 3_600)
    }

    let report = try rig.sweep(database, in: rig.folder)

    #expect(report.removed == 3)
    #expect(report.lost == 0)
    #expect(rig.logged(in: rig.folder) == 0)
    #expect(rig.exists(segment.file, in: rig.folder))
}

@Test(arguments: [false, true])
func aSweepDuringADeleteLeavesAWaitingNoteForTheNextOne(deleteFinishes: Bool) throws {
    let rig = try Rig()
    defer { rig.remove() }
    let database = try rig.open(rig.folder)
    let segment = try rig.write(rig.folder)
    let note = PendingMediaRows.sidecarPath(for: segment.file)
    try PendingMediaRows.keep(.audio(segment), in: rig.files(in: rig.folder))
    try rig.setAge(rig.folder.appendingPathComponent(note), 3_600)
    let removal = MediaRemoval(in: rig.folder)
    let media = MediaFolder(dataDirectory: rig.folder)
    try media.delete(segment.file)

    #expect(try rig.sweep(database, in: rig.folder).lost == 0)
    #expect(rig.exists(note, in: rig.folder))
    if deleteFinishes { try media.delete(note) }
    removal.end()

    #expect(try rig.sweep(database, in: rig.folder).lost == (deleteFinishes ? 0 : 1))
    #expect(!rig.exists(note, in: rig.folder))
    #expect(rig.logged(in: rig.folder) == (deleteFinishes ? 0 : 1))
}

@Test(arguments: [false, true])
func aDamagedRecordingOfAnEarlierHistoryIsCountedOnce(hasItsRow: Bool) throws {
    let rig = try Rig()
    defer { rig.remove() }
    let database = try rig.open(rig.folder, startedAt: rig.now.addingTimeInterval(60))
    let segment = try rig.write(rig.folder)
    try PendingMediaRows.keep(.audio(segment), in: rig.files(in: rig.folder))
    if hasItsRow { _ = try database.audioSegments.insert(segment) }
    let url = rig.folder.appendingPathComponent(segment.file)
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: 1_000)
    try handle.close()
    try rig.setAge(url, 3_600)

    #expect(try rig.sweep(database, in: rig.folder).lost == 1)
    #expect(try rig.sweep(database, in: rig.folder).lost == 0)

    #expect(rig.exists(segment.file, in: rig.folder) == !hasItsRow)
    #expect(!rig.exists(PendingMediaRows.sidecarPath(for: segment.file), in: rig.folder))
    #expect(rig.logged(in: rig.folder) == 1)
}

@Test func lossesCountedAtTheSameTimeAreAllLogged() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let log = MediaLossLog(dataDirectory: rig.folder)

    DispatchQueue.concurrentPerform(iterations: 200) { _ in log.record(1, at: rig.now) }

    #expect(log.entries().count == 200)
}
