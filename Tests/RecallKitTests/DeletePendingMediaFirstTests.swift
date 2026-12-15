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
    case oldFileInRange
    case immutablePendingSidecar
    case failedMediaRemoval
    case failedSidecarRemoval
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
    let committed: [DeleteStop] = [
        .afterRecoveryCommit, .savedOutsideRange, .oldFileInRange, .failedSidecarRemoval,
    ]
    if committed.contains(stop) {
        try database.insert(row)
    }
    if stop == .oldFileInRange {
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-600)],
            ofItemAtPath: url.path
        )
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

    if stop == .immutablePendingSidecar {
        let sidecar = try mediaFolder.url(for: PendingMediaRows.sidecarPath(for: path))
        let manager = FileManager.default
        try manager.setAttributes([.immutable: true], ofItemAtPath: sidecar.path)
        defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: sidecar.path) }
        do {
            try deleter.deleteLast(minutes: 5, now: now)
            Issue.record("Delete ignored the locked sidecar")
        } catch let error as POSIXError {
            #expect(error.code == .EPERM)
        }
        #expect(manager.fileExists(atPath: sidecar.path))
        #expect(manager.fileExists(atPath: url.path))
        #expect(try database.video.segments(from: .distantPast, to: .distantFuture).isEmpty)
        try manager.setAttributes([.immutable: false], ofItemAtPath: sidecar.path)
    }

    if stop == .failedMediaRemoval || stop == .failedSidecarRemoval {
        let sidecar = stop == .failedSidecarRemoval
        do {
            _ = try database.deleteRecords(
                from: now.addingTimeInterval(-300),
                to: .distantFuture,
                discardPendingIn: mediaFolder
            ) { target in
                if target.pathExtension == (sidecar ? "row" : "enc") {
                    throw POSIXError(.EACCES)
                }
                return try PendingMediaRows.unlinkPending(target)
            }
            Issue.record("The delete ignored a removal error")
        } catch let error as POSIXError {
            #expect(error.code == .EACCES)
        }
        #expect(PendingMediaRows.count(in: mediaFolder) == 1)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let rows = try database.video.segments(from: .distantPast, to: .distantFuture)
        #expect(rows.count == (sidecar ? 1 : 0))
    }

    let report = try deleter.deleteLast(minutes: 5, now: now)
    #expect(try database.pins.newest().isEmpty)
    #expect(report.filesDeleted == (stop == .savedOutsideRange ? 1 : 2))
    #expect(report.fileErrors.isEmpty)
    #expect(PendingMediaRows.count(in: mediaFolder) == 0)
    let recovery = PendingMediaRows.recover(into: database, files: files)

    #expect(recovery.recovered == 0)
    #expect(recovery.lost == 0)
    #expect(recovery.errors.isEmpty)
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

@Test func removingAnAlreadyAbsentPendingFileIsHarmless() throws {
    let missing = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathComponent(".absent.row")
    #expect(try PendingMediaRows.unlinkPending(missing) == false)
}

@Test func invalidMediaRootRollsBackAndMissingRootAllowsRetry() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let media = MediaFolder(dataDirectory: folder)
    let deleter = RecentDeleter(database: database, mediaFolder: media)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let pin = try database.pins.insert(Pin(time: now, app: "Notes", title: "Fixture"))
    let invalid = folder.appendingPathComponent(MediaFolder.folderName, isDirectory: false)
    let sentinel = Data([9, 7])
    try sentinel.write(to: invalid)
    do {
        try deleter.deleteLast(minutes: 5, now: now)
        Issue.record("A regular file was accepted as an empty media directory")
    } catch let error as POSIXError {
        #expect(error.code == .ENOTDIR)
    }
    #expect(try database.pins.newest() == [pin])
    #expect(try Data(contentsOf: invalid) == sentinel)

    try FileManager.default.removeItem(at: invalid)
    let report = try deleter.deleteLast(minutes: 5, now: now)
    #expect(report.filesDeleted == 0)
    #expect(report.fileErrors.isEmpty)
    #expect(try database.pins.newest().isEmpty)
}

@Test func recentDeleteSkipsLinkedSubdirectories() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let media = MediaFolder(dataDirectory: folder)
    let other = folder.appendingPathComponent("unrelated")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: media.root, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        at: media.root.appendingPathComponent("link"),
        withDestinationURL: other
    )
    let original = other.appendingPathComponent("clip.mp4.enc")
    let sidecar = other.appendingPathComponent(".clip.row")
    let sentinel = Data([9, 7])
    try sentinel.write(to: original)
    try sentinel.write(to: sidecar)
    let deleter = RecentDeleter(database: database, mediaFolder: media)
    let report = try deleter.deleteLast(minutes: 5)
    #expect(report.filesDeleted == 0)
    #expect(try Data(contentsOf: original) == sentinel)
    #expect(try Data(contentsOf: sidecar) == sentinel)
}

@Test func boundedPendingDeletionRespectsBothEdgesAndRejectsAmbiguousSiblings() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let manager = FileManager.default
    defer { try? manager.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let media = MediaFolder(dataDirectory: folder)
    try manager.createDirectory(at: media.root, withIntermediateDirectories: true)
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let end = start.addingTimeInterval(60)
    var pairs: [(URL, URL)] = []
    for seconds in [-1, 0, 60, 61] {
        let name = UUID().uuidString
        let payload = media.root.appendingPathComponent("\(name).mp4.enc")
        let sidecar = media.root.appendingPathComponent(".\(name).row")
        try Data([1]).write(to: payload)
        try Data([2]).write(to: sidecar)
        try manager.setAttributes(
            [.modificationDate: start.addingTimeInterval(Double(seconds))],
            ofItemAtPath: payload.path
        )
        pairs.append((payload, sidecar))
    }
    let sibling = pairs[1].0.appendingPathExtension("extra")
    try Data([3]).write(to: sibling)
    for (timestamp, upperBound) in [(end, end), (start.addingTimeInterval(-1), Date.distantFuture)]
    {
        try manager.setAttributes([.modificationDate: timestamp], ofItemAtPath: sibling.path)
        #expect(throws: POSIXError(.EINVAL)) {
            _ = try database.deleteRecords(from: start, to: upperBound, discardPendingIn: media)
        }
        #expect(manager.fileExists(atPath: sibling.path))
        for (payload, sidecar) in pairs {
            #expect(manager.fileExists(atPath: payload.path))
            #expect(manager.fileExists(atPath: sidecar.path))
        }
    }
    try manager.removeItem(at: sibling)
    let result = try database.deleteRecords(from: start, to: end, discardPendingIn: media)
    #expect(result.pendingFilesDeleted == 2)
    for (index, pair) in pairs.enumerated() {
        #expect(manager.fileExists(atPath: pair.0.path) == (index != 1))
        #expect(manager.fileExists(atPath: pair.1.path) == (index != 1))
    }
}
