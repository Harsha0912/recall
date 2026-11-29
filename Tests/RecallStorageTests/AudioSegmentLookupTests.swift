import Foundation
import RecallCore
import RecallStorage
import Testing

@Test func anAudioSegmentCanBeFoundByID() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-lookup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase(
        databaseURL: folder.appendingPathComponent("recall.db"),
        keyStore: InMemoryKeyStore()
    )
    let saved = try database.audioSegments.insert(
        AudioSegment(
            stream: .mic,
            file: "media/audio/2026-11-28/a.m4a.enc",
            startedAt: Date(timeIntervalSince1970: 10),
            endedAt: Date(timeIntervalSince1970: 25),
            bytes: 1_000
        )
    )

    #expect(try database.audioSegments.segment(id: try #require(saved.id)) == saved)
    #expect(try database.audioSegments.segment(id: 999) == nil)
}
