import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallAudio
@testable import RecallStorage

@Test(arguments: [false, true], [false, true])
func droppedSoundIsRecordedForTheBackupAndNeverHeldBackByIt(isDamaged: Bool, isCut: Bool) throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = DatabaseKey.random()
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    _ = try database.backupLine()
    let saver = AudioSegmentSaver(
        database: database,
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: key,
                playbackFolder: folder.appendingPathComponent("playback")
            )
        },
        workFolder: folder.appendingPathComponent("work")
    )
    func clip() throws -> AudioSegment.Identity {
        let samples = (0..<16_000).map { Float(sin(Double($0) / 12)) * 0.3 }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return try #require(
            try saver.save(AudioChunk(stream: .mic, startedAt: start, samples: samples)).identity
        )
    }
    let dropped = try clip()
    let kept = try clip()
    if isDamaged { try database.database.execute("DROP TABLE backup_deletions") }

    let row = try #require(try database.audioSegments.segment(id: dropped.id))
    let end = Date(timeIntervalSince1970: 1_800_000_001)
    let part = AudioChunk(
        stream: .mic,
        startedAt: row.startedAt,
        samples: Array(repeating: 0.1, count: 8_000)
    )
    let older = saver.delete(segments: [dropped], keeping: isCut ? [dropped: part] : [:])

    #expect(older.count == (isCut ? 1 : 0))
    #expect(older.allSatisfy { $0.endedAt < end })
    let parts = older.compactMap(\.audioSegment?.file)
    #expect(parts.count == older.count)
    #expect(try database.mediaFilePaths() == Set([kept.file] + parts))
    let left = folder.appendingPathComponent(dropped.file).path
    #expect(!FileManager.default.fileExists(atPath: left))
    #expect(try database.recordedLine()?.deletions == 1)
    if !isDamaged {
        let rows = try database.deletionsWaitingForBackup().map(\.rows)
        #expect(rows == [DeletedRows(audio: [dropped.file])])
    }
}
