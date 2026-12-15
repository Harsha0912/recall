import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallStorage

enum PendingRecoveryWait: CaseIterable, Sendable {
    case nothing
    case deleteRecent
    case swapMediaFile
}

@Test(arguments: PendingRecoveryWait.allCases)
func pendingVideoRecoveryChecksAgainAfterWaitingForTheLock(_ during: PendingRecoveryWait) throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-pending-delete-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keyStore = InMemoryKeyStore()
    let database = try RecallDatabase.open(in: folder, keyStore: keyStore)
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    let now = Date()
    let plain = Data(repeating: 4, count: 4_000)
    let path = try files.write(plain, kind: .video, startedAt: now, fileExtension: "mp4")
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
    let other = try RecallDatabase(
        databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
        keyStore: keyStore
    )
    database.database.setBusyTimeout(milliseconds: 0)
    try other.database.execute("BEGIN IMMEDIATE")
    let mediaFolder = MediaFolder(dataDirectory: folder)
    let deleter = RecentDeleter(database: other, mediaFolder: mediaFolder)
    let otherFinishes = BusyRetry(attempts: 2) {
        try? other.database.execute("COMMIT")
        switch during {
        case .nothing:
            break
        case .deleteRecent:
            _ = try? deleter.deleteLast(minutes: 5, now: now)
        case .swapMediaFile:
            try? files.delete(path)
            try? files.write(plain, at: path)
        }
    }

    let report = PendingMediaRows.recover(into: database, files: files, busyRetry: otherFinishes)

    let saved = try database.video.segments(from: .distantPast, to: .distantFuture)
    let savedFrames = try database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(report.errors.isEmpty)
    switch during {
    case .nothing:
        #expect(report.recovered == 1)
        #expect(saved.map(\.file) == [path])
        #expect(savedFrames.count == 1)
    case .deleteRecent:
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(PendingMediaRows.count(in: mediaFolder) == 0)
        #expect(report.recovered == 0)
        #expect(saved.isEmpty)
        #expect(savedFrames.isEmpty)
    case .swapMediaFile:
        #expect(report.recovered == 0)
        #expect(saved.isEmpty)
        #expect(savedFrames.isEmpty)
    }
}
