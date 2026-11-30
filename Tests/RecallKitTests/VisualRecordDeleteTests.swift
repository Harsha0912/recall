import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@Test func deletingTheLastMinutesRemovesTheVideoBytes() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-visual-delete-\(UUID().uuidString)")
    let key = DatabaseKey.random()
    let context = CaptureContext(
        config: RecallConfig(dataDirectory: folder),
        hardware: .heavy,
        database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: key,
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    )
    let now = Date()
    let segmentStart = now.addingTimeInterval(-120)

    // One segment as the visual record saves it: an encrypted file in
    // media/video and its rows.
    let file = try context.mediaFiles.store().write(
        Data(repeating: 7, count: 4_096),
        kind: .video,
        startedAt: segmentStart,
        fileExtension: "mp4"
    )
    let segment = try context.database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: file,
            startedAt: segmentStart,
            endedAt: now,
            bytes: 4_096,
            width: 320,
            height: 192
        )
    )
    try context.database.video.insertFrame(
        FrameRecord(
            capturedAt: segmentStart,
            displayID: 1,
            videoSegmentID: try #require(segment.id),
            offsetMilliseconds: 0
        )
    )
    let fileURL = folder.appendingPathComponent(file)
    #expect(FileManager.default.fileExists(atPath: fileURL.path))

    let report = try RecentDeleter(
        database: context.database,
        mediaFolder: MediaFolder(dataDirectory: folder)
    ).deleteLast(minutes: 1, now: now)

    // The segment only overlaps the last minute by half, and goes whole.
    #expect(report.records.videoSegments.count == 1)
    #expect(report.records.frames == 1)
    #expect(report.filesDeleted == 1)
    #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    #expect(try context.database.video.frameCount() == 0)
}
