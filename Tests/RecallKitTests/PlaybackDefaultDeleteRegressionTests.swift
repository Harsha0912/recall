import Foundation
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@Test func aDeleteFindsLeftOverPlaybackCopiesWithoutBeingToldWhere() throws {
    let folder = temporaryFolder()
    let playback = EncryptedFileStore.playbackFolder(for: folder)
    defer {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: playback)
    }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try FileManager.default.createDirectory(at: playback, withIntermediateDirectories: true)
    let ended = playback.appendingPathComponent("\(pid_t.max)_\(UUID().uuidString).mp4")
    try Data([1]).write(to: ended)

    let report = try RecentDeleter(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: folder)
    ).deleteLast(minutes: 5)

    #expect(!FileManager.default.fileExists(atPath: ended.path))
    #expect(!report.hasFailures)
}
