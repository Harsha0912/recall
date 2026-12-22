import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallKit
@testable import RecallStorage

private let day: TimeInterval = 86_400

private struct SavedHistory {
    let folder = temporaryFolder()
    let keys = InMemoryKeyStore()
    let mediaKey = DatabaseKey.random()
    let now = Date()

    var file: URL { folder.appendingPathComponent(RecallDatabase.fileName) }
    var mediaFolder: MediaFolder { MediaFolder(dataDirectory: folder) }
    var media: LazyMediaFiles {
        LazyMediaFiles { [folder, mediaKey] in
            try EncryptedFileStore(
                dataDirectory: folder,
                key: mediaKey,
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    }

    func open() throws -> RecallDatabase {
        try CaptureContext.openDatabase(in: folder, keyStore: keys, reopening: nil)
    }

    @discardableResult
    func record(_ age: TimeInterval, _ kind: MediaKind = .audio, in database: RecallDatabase?)
        throws -> String
    {
        let at = now - age
        let path = try media.store().write(
            Data(repeating: 7, count: 4_000),
            kind: kind,
            startedAt: at,
            fileExtension: kind == .audio ? "m4a" : "mp4"
        )
        let bytes = try EncryptedFileStore.size(of: mediaFolder.url(for: path))
        if kind == .audio {
            _ = try database?.audioSegments.insert(
                AudioSegment(
                    stream: .mic,
                    file: path,
                    startedAt: at,
                    endedAt: at + 30,
                    bytes: bytes
                )
            )
        } else {
            _ = try database?.insertVideo(
                VideoSegment(
                    displayID: 1,
                    file: path,
                    startedAt: at,
                    endedAt: at + 30,
                    bytes: bytes,
                    width: 64,
                    height: 36
                ),
                frames: [PendingFrame(capturedAt: at, offsetMilliseconds: 0)]
            )
        }
        try FileManager.default.setAttributes(
            [.creationDate: at, .modificationDate: at],
            ofItemAtPath: mediaFolder.url(for: path).path
        )
        return path
    }

    func fill() throws -> [String] {
        let database = try open()
        let paths = try [9.0, 5, 2].flatMap {
            try [record($0 * day, in: database), record($0 * day, .video, in: database)]
        }
        try FileManager.default.setAttributes(
            [.creationDate: now - 30 * day],
            ofItemAtPath: file.path
        )
        return paths
    }

    func loseDatabase(_ how: HistoryLoss) throws {
        for end in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + end) }
        switch how {
        case .missing, .replaced: try FileManager.default.removeItem(at: file)
        case .emptied: try FileHandle(forWritingTo: file).truncate(atOffset: 0)
        }
        if how == .replaced { try record(60, in: open()) }
    }

    func cleanUp(_ database: RecallDatabase, _ run: CleanupRun, at time: Date) throws {
        switch run {
        case .start:
            _ = try MediaSweep(database: database, mediaFolder: mediaFolder, mediaFiles: media)
                .run(now: time)
        case .retention:
            _ = try RetentionJob(
                database: database,
                mediaFolder: mediaFolder,
                policy: RetentionPolicy(videoDays: 14, audioDays: 30, textDays: nil),
                mediaFiles: media
            ).run(now: time)
        }
    }

    func left(_ paths: [String]) -> Int {
        paths.count {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }

    func clean() { try? FileManager.default.removeItem(at: folder) }
}

enum HistoryLoss: CaseIterable, Sendable { case missing, emptied, replaced }
enum CleanupRun: CaseIterable, Sendable { case start, retention }

@Test(arguments: HistoryLoss.allCases, CleanupRun.allCases)
func cleanupKeepsTheRecordingsOfALostHistory(loss: HistoryLoss, cleanup: CleanupRun) throws {
    let history = SavedHistory()
    defer { history.clean() }
    let paths = try history.fill()
    try #require(history.left(paths) == 6)
    try history.loseDatabase(loss)

    let database = try history.open()
    let times: [TimeInterval] = [20 * 60, day, 3 * day]
    for later in times {
        try history.cleanUp(database, cleanup, at: history.now + later)
        #expect(history.left(paths) == 6, "\(loss), \(cleanup), \(Int(later / 60)) minutes later")
    }
}

@Test(arguments: CleanupRun.allCases)
func leftoversGoAfterEverythingWasDeletedOnPurpose(cleanup: CleanupRun) throws {
    let history = SavedHistory()
    defer { history.clean() }
    let paths = try history.fill()
    let database = try history.open()
    _ = try database.deleteRecords(from: .distantPast, to: .distantFuture)
    try #require(history.left(paths) == 6)

    try history.cleanUp(database, cleanup, at: history.now + 60)

    #expect(history.left(paths) == 0)
}
