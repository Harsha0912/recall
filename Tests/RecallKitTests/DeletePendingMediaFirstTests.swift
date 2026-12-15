import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallStorage

enum DeleteStop: CaseIterable, Sendable {
    case never
    case abortDuringDelete
    case beforeRecovery
    case afterRecoveryCommit
    case savedOutsideRange
}

@Test(arguments: DeleteStop.allCases)
func deletingPendingVideoCanRetryAfterAFailedDelete(_ stop: DeleteStop) throws {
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
    let recorded = stop == .savedOutsideRange ? now.addingTimeInterval(-600) : now
    let path = try files.write(
        Data(repeating: 4, count: 4_000),
        kind: .video,
        startedAt: recorded,
        fileExtension: "mp4"
    )
    let url = folder.appendingPathComponent(path)
    let segment = VideoSegment(
        displayID: 1,
        file: path,
        startedAt: recorded,
        endedAt: recorded.addingTimeInterval(5),
        bytes: try EncryptedFileStore.size(of: url),
        width: 320,
        height: 192
    )
    let frames = [PendingFrame(capturedAt: recorded, offsetMilliseconds: 0)]
    let row = MediaRow.video(segment, frames: frames)
    try PendingMediaRows.keep(row, in: files)
    if stop == .afterRecoveryCommit || stop == .savedOutsideRange {
        try database.insert(row)
    }
    let mediaFolder = MediaFolder(dataDirectory: folder)
    let deleter = RecentDeleter(database: database, mediaFolder: mediaFolder)
    let blocker = try RecallDatabase(
        databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
        keyStore: keyStore
    )
    database.database.setBusyTimeout(milliseconds: 0)

    if stop == .beforeRecovery || stop == .afterRecoveryCommit {
        try blocker.database.execute("BEGIN IMMEDIATE")
        do {
            try deleter.deleteLast(minutes: 5, now: now)
            Issue.record("A locked database accepted the deletion")
        } catch {
            #expect(BusyRetry.isBusy(error))
        }
        try blocker.database.execute("COMMIT")
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(PendingMediaRows.count(in: mediaFolder) == 1)
        let expected = stop == .afterRecoveryCommit ? 1 : 0
        let saved = try database.video.segments(from: .distantPast, to: .distantFuture)
        #expect(saved.count == expected)
        #expect(try database.video.frames(from: .distantPast, to: .distantFuture).count == expected)
    }

    if stop == .abortDuringDelete {
        try database.pins.insert(Pin(time: now, app: "Notes", title: "Fixture"))
        try database.database.execute(
            """
            CREATE TEMP TRIGGER stop_delete BEFORE DELETE ON pins
            BEGIN SELECT RAISE(ABORT, 'fixture abort'); END
            """
        )
        do {
            try deleter.deleteLast(minutes: 5, now: now)
            Issue.record("Delete ignored the abort")
        } catch StorageError.sqlite(_, let message) {
            #expect(message.contains("fixture abort"))
        }
        try database.database.execute("DROP TRIGGER stop_delete")
        #expect(try database.pins.newest().count == 1)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(PendingMediaRows.count(in: mediaFolder) == 1)
    }

    let report = try deleter.deleteLast(minutes: 5, now: now)
    #expect(try database.pins.newest().isEmpty)
    #expect(report.filesDeleted == (stop == .savedOutsideRange ? 1 : 2))
    #expect(report.fileErrors.isEmpty)
    let recovery = PendingMediaRows.recover(into: database, files: files)

    #expect(recovery.recovered == 0)
    let saved = try database.video.segments(from: .distantPast, to: .distantFuture)
    let savedFrames = try database.video.frames(from: .distantPast, to: .distantFuture)
    if stop == .savedOutsideRange {
        #expect(saved.map(\.file) == [path])
        #expect(savedFrames.count == 1)
        #expect(FileManager.default.fileExists(atPath: url.path))
    } else {
        #expect(saved.isEmpty)
        #expect(savedFrames.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
    #expect(PendingMediaRows.count(in: mediaFolder) == 0)
}
