import Foundation
import RecallCore
import RecallStorage
import Testing

/// Saves an encrypted file and a segment row that runs from `start` to `end`.
private func saveSegment(
    _ start: TimeInterval,
    _ end: TimeInterval,
    in database: RecallDatabase,
    files: EncryptedFileStore
) throws -> VideoSegment {
    let path = try files.write(
        Data("not really a movie".utf8),
        kind: .video,
        startedAt: Date(timeIntervalSince1970: start),
        fileExtension: "mp4"
    )
    let segment = try database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: path,
            startedAt: Date(timeIntervalSince1970: start),
            endedAt: Date(timeIntervalSince1970: end),
            bytes: 18,
            width: 320,
            height: 192
        )
    )
    try database.video.insertFrame(
        FrameRecord(
            capturedAt: Date(timeIntervalSince1970: start),
            displayID: 1,
            videoSegmentID: try #require(segment.id),
            offsetMilliseconds: 0
        )
    )
    return segment
}

@Test func purgeDeletesOldSegmentsTheirFramesAndFiles() throws {
    let temp = try TempDatabase()
    let folder = temp.url.deletingLastPathComponent()
    let database = try temp.openDatabase()
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    let old = try saveSegment(0, 300, in: database, files: files)
    let straddling = try saveSegment(900, 1_200, in: database, files: files)
    let recent = try saveSegment(2_000, 2_300, in: database, files: files)

    let purged = try VideoRetention(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: folder)
    ).purgeVideo(olderThan: Date(timeIntervalSince1970: 1_000))

    // Only a segment that ended before the cutoff goes; one that is still
    // running at the cutoff stays whole.
    #expect(purged.map(\.id) == [old.id])
    let left = try database.video.segments(from: .distantPast, to: .distantFuture)
    #expect(left.map(\.id) == [straddling.id, recent.id])
    #expect(try database.video.frameCount() == 2)
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(old.file).path))
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(recent.file).path))
}

@Test func purgingNothingIsFine() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    let purged = try VideoRetention(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: temp.url.deletingLastPathComponent())
    ).purgeVideo(olderThan: Date())
    #expect(purged.isEmpty)
}

@Test func purgeLeavesNoOldPageCopiesInTheWAL() throws {
    let temp = try TempDatabase()
    let folder = temp.url.deletingLastPathComponent()
    let database = try temp.openDatabase()
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    _ = try saveSegment(0, 300, in: database, files: files)

    try VideoRetention(database: database, mediaFolder: MediaFolder(dataDirectory: folder))
        .purgeVideo(olderThan: Date(timeIntervalSince1970: 1_000))

    let wal = try FileManager.default.attributesOfItem(atPath: temp.url.path + "-wal")
    #expect((wal[.size] as? NSNumber)?.intValue == 0)
}
