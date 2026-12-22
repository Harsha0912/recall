import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private func saveClip(
    _ files: EncryptedFileStore,
    into database: RecallDatabase,
    at date: Date
) throws -> String {
    let path = try files.write(
        Data(repeating: 7, count: 4_000),
        kind: .video,
        startedAt: date,
        fileExtension: "mp4"
    )
    let size = try EncryptedFileStore.size(of: files.folder.url(for: path))
    _ = try database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: path,
            startedAt: date,
            endedAt: date.addingTimeInterval(5),
            bytes: size,
            width: 64,
            height: 36
        )
    )
    return path
}

@Test func aGoodClipWhoseSaveWasLostWithTheJournalIsKeptOrCountedAsLost() throws {
    let root = try makeTemporaryFolder("round-three-journal")
    defer { try? FileManager.default.removeItem(at: root) }
    let before = root.appendingPathComponent("before", isDirectory: true)
    let after = root.appendingPathComponent("after", isDirectory: true)
    try FileManager.default.createDirectory(at: before, withIntermediateDirectories: true)
    let keys = InMemoryKeyStore()
    let fileKey = DatabaseKey.random()
    let now = Date()
    let database = try RecallDatabase.open(in: before, keyStore: keys)
    let files = try EncryptedFileStore(
        dataDirectory: before,
        key: fileKey,
        playbackFolder: root.appendingPathComponent("playback-before")
    )
    let first = try saveClip(files, into: database, at: now.addingTimeInterval(-7_200))
    let journal = "\(RecallDatabase.fileName)-wal"
    let whole = try Data(contentsOf: before.appendingPathComponent(journal)).count
    let second = try saveClip(files, into: database, at: now.addingTimeInterval(-3_600))

    try FileManager.default.copyItem(at: before, to: after)
    let handle = try FileHandle(forWritingTo: after.appendingPathComponent(journal))
    try #require(try handle.seekToEnd() > UInt64(whole))
    try handle.truncate(atOffset: UInt64(whole))
    try handle.close()
    try? FileManager.default.removeItem(
        at: after.appendingPathComponent("\(RecallDatabase.fileName)-shm")
    )
    for path in [first, second] {
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-3_600)],
            ofItemAtPath: after.appendingPathComponent(path).path
        )
    }

    let reopened = try RecallDatabase.open(in: after, keyStore: keys)
    let kept = try EncryptedFileStore(
        dataDirectory: after,
        key: fileKey,
        playbackFolder: root.appendingPathComponent("playback-after")
    )
    try #require(try reopened.mediaFilePaths() == [first])
    let report = try MediaSweep(
        database: reopened,
        mediaFolder: MediaFolder(dataDirectory: after),
        playbackFolder: root.appendingPathComponent("playback-after"),
        mediaFiles: LazyMediaFiles { kept }
    ).run(now: now)

    #expect(FileManager.default.fileExists(atPath: after.appendingPathComponent(first).path))
    let secondIsThere = FileManager.default.fileExists(
        atPath: after.appendingPathComponent(second).path
    )
    let losses = MediaLossLog(dataDirectory: after).entries().count
    #expect(
        secondIsThere || losses == 1,
        "the clip was removed, lost \(report.lost), logged \(losses), removed \(report.removed)"
    )
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var isSet = false
    var value: Bool { lock.withLock { isSet } }
    func set() { lock.withLock { isSet = true } }
}

@Test(.timeLimit(.minutes(10)))
func aDeleteFinishesWhileAnotherProcessSavesAndRemovesFiles() async throws {
    let folder = try makeTemporaryFolder("round-three-delete")
    defer { try? FileManager.default.removeItem(at: folder) }
    let media = MediaFolder(dataDirectory: folder)
    let day = media.root.appendingPathComponent("video/2026-12-01", isDirectory: true)
    try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
    for index in 0..<200 {
        try Data("x".utf8).write(to: day.appendingPathComponent("clip-\(index).mp4.enc"))
    }
    let done = Flag()
    let saving = Task.detached {
        var index = 0
        while !done.value {
            let url = day.appendingPathComponent(".note-\(index % 50).row")
            FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8))
            try? FileManager.default.removeItem(at: url)
            index += 1
        }
        return index
    }
    var failures: [String] = []
    for _ in 0..<300 {
        do {
            _ = try PendingMediaRows.discard(
                in: media,
                writtenSince: .distantFuture.addingTimeInterval(-1),
                before: .distantFuture,
                deleting: [],
                remove: { _ in false },
                preserving: { [] }
            )
        } catch {
            failures.append("\(error)")
        }
        await Task.yield()
    }
    done.set()
    let saves = await saving.value
    #expect(saves > 0)
    #expect(failures.isEmpty, "\(failures.count) of 300 failed, first: \(failures.first ?? "")")
}
