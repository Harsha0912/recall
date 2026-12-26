import Foundation
import RecallCore
import Testing

@testable import RecallAudio
@testable import RecallStorage

private let drive = ProcessInfo.processInfo.environment["RECALL_TEST_EXFAT"]

@Test(.enabled(if: drive != nil))
func audioIsSavedOnAnExFATDrive() throws {
    let disk = try #require(drive)
    var info = statfs()
    try #require(statfs(disk, &info) == 0)
    let kind = withUnsafeBytes(of: info.f_fstypename) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }
    try #require(kind == "exfat")
    let folder = URL(fileURLWithPath: disk).appendingPathComponent("audio-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let store = try EncryptedFileStore(dataDirectory: folder, key: DatabaseKey.random())
    let saver = AudioSegmentSaver(
        database: database,
        mediaFiles: LazyMediaFiles { store },
        workFolder: folder.appendingPathComponent("work")
    )
    let saved = try saver.save(
        AudioChunk(
            stream: .mic,
            startedAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
            samples: TestAudio.syllables(seconds: 1)
        )
    )
    let sound = try store.read(saved.file)
    #expect(!sound.isEmpty)
    let id = try #require(saved.id)
    #expect(try database.audioSegments.segment(id: id)?.file == saved.file)
    #expect(throws: CocoaError.self) { try store.write(Data("other".utf8), at: saved.file) }
    #expect(try store.read(saved.file) == sound)
    let names = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
    #expect(!names.contains { $0.hasSuffix(".partial") })
}
