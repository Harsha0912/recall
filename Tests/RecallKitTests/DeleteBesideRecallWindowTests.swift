import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

@Test(arguments: [false, true])
func deletingAnOldMomentKeepsOrdinaryVideoBesideRecallsOwn(ordinaryText: Bool) throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-delete-beside-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    let now = Date()
    let old = now.addingTimeInterval(-86_400)

    func moment(_ app: String, _ bundleID: String, at time: Date) throws -> Moment {
        let moment = Moment(
            timestamp: time,
            appName: app,
            bundleID: bundleID,
            windowTitle: app,
            text: "ledger",
            source: .accessibility,
            updatedAt: time.addingTimeInterval(5)
        )
        try database.moments.insert(moment)
        return moment
    }
    func video(showing copies: [UUID]) throws -> VideoSegment {
        let path = try files.write(
            Data("movie".utf8),
            kind: .video,
            startedAt: now,
            fileExtension: "mp4"
        )
        return try database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: now,
                endedAt: now.addingTimeInterval(4),
                bytes: 5,
                width: 64,
                height: 36
            ),
            frames: [
                PendingFrame(capturedAt: now.addingTimeInterval(1), offsetMilliseconds: 1_000)
            ],
            showing: copies
        )
    }

    _ = try moment("Notes", "com.apple.Notes", at: old)
    if ordinaryText { _ = try moment("Mail", "com.apple.mail", at: now) }
    let copy = try moment(OwnApp.name, OwnApp.bundleID, at: now)
    let ordinary = try video(showing: [])
    let recall = try video(showing: [copy.id])
    let media = MediaFolder(dataDirectory: folder)
    func isStored(_ segment: VideoSegment) throws -> [Bool] {
        [
            try database.video.segment(id: try #require(segment.id)) != nil,
            FileManager.default.fileExists(atPath: try media.url(for: segment.file).path),
        ]
    }
    #expect(try isStored(ordinary) == [true, true])
    #expect(try isStored(recall) == [true, true])
    #expect(try database.video.frameCount() == 2)

    let report = try RecentDeleter(database: database, mediaFolder: media)
        .delete(from: old.addingTimeInterval(-1), to: old.addingTimeInterval(1))

    #expect(report.records.videoSegments.map(\.id) == [recall.id])
    #expect(try isStored(recall) == [false, false])
    #expect(try isStored(ordinary) == [true, true])
    #expect(try database.video.frameCount() == 1)
}
