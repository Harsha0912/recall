import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallStorage

enum DeleteStop: CaseIterable, Sendable {
    case never
    case afterItsFirstStep
}

@Test(arguments: DeleteStop.allCases)
func recoveryRunningMidDeleteBringsBackNoPendingVideo(_ stop: DeleteStop) throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-delete-pending-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keyStore = InMemoryKeyStore()
    let database = try RecallDatabase.open(in: folder, keyStore: keyStore)
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    let now = Date()
    let path = try files.write(
        Data(repeating: 4, count: 4_000),
        kind: .video,
        startedAt: now,
        fileExtension: "mp4"
    )
    let url = folder.appendingPathComponent(path)
    let segment = VideoSegment(
        displayID: 1,
        file: path,
        startedAt: now,
        endedAt: now.addingTimeInterval(5),
        bytes: try EncryptedFileStore.size(of: url),
        width: 320,
        height: 192
    )
    let frames = [PendingFrame(capturedAt: now, offsetMilliseconds: 0)]
    try PendingMediaRows.keep(.video(segment, frames: frames), in: files)
    let mediaFolder = MediaFolder(dataDirectory: folder)
    let deleter = RecentDeleter(database: database, mediaFolder: mediaFolder)
    let blocker = try RecallDatabase(
        databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
        keyStore: keyStore
    )
    database.database.setBusyTimeout(milliseconds: 0)

    switch stop {
    case .never:
        let report = try deleter.deleteLast(minutes: 5, now: now)
        #expect(report.filesDeleted == 2)
    case .afterItsFirstStep:
        try blocker.database.execute("BEGIN IMMEDIATE")
        #expect(throws: (any Error).self) {
            try deleter.deleteLast(minutes: 5, now: now)
        }
    }
    let blockerFinishes = BusyRetry(attempts: 2) {
        try? blocker.database.execute("COMMIT")
    }
    let recovery = PendingMediaRows.recover(
        into: database,
        files: files,
        busyRetry: blockerFinishes
    )

    #expect(recovery.recovered == 0)
    #expect(try database.video.segments(from: .distantPast, to: .distantFuture).isEmpty)
    #expect(try database.video.frames(from: .distantPast, to: .distantFuture).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(PendingMediaRows.count(in: mediaFolder) == 0)
}
