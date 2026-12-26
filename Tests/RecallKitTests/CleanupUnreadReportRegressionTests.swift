import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallKit
@testable import RecallStorage

@Test func aCleanupReportsTheRecordingItCouldNotReadYet() throws {
    let folder = temporaryFolder("recall-cleanup-unread")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try HistoryStart.mark(database.fileURL, at: Date(timeIntervalSince1970: 1_600_000_000))
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let path = try files.write(
        Data(repeating: 7, count: 4_000),
        kind: .audio,
        startedAt: now,
        fileExtension: "m4a"
    )
    let recording = folder.appendingPathComponent(path)
    let segment = AudioSegment(
        stream: .mic,
        file: path,
        startedAt: now,
        endedAt: now.addingTimeInterval(5),
        bytes: try EncryptedFileStore.size(of: recording)
    )
    try PendingMediaRows.keep(.audio(segment), in: files)

    let report = try RetentionJob(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: folder),
        policy: RetentionPolicy(videoDays: 14, audioDays: 30),
        mediaFiles: LazyMediaFiles { throw CocoaError(.fileReadUnknown) }
    ).run(now: now)

    #expect(report.unreadRecordings == 1)
    #expect(report.summary.contains("Kept 1 recording that could not be read yet"))
    #expect(FileManager.default.fileExists(atPath: recording.path))
}
