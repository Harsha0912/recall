import Foundation
import RecallCore
import RecallStorage
import Testing

@Test func aFrameStampChangesWhenSavedFramesOrTheirOwnersChange() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-stamp-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase(
        databaseURL: folder.appendingPathComponent("recall.db"),
        keyStore: InMemoryKeyStore()
    )
    let start = Date(timeIntervalSince1970: 1_000)
    func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
    func save(_ seconds: TimeInterval) throws {
        _ = try database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: "synthetic-\(UUID().uuidString).mp4",
                startedAt: at(seconds),
                endedAt: at(seconds + 1),
                bytes: 0,
                width: 320,
                height: 192
            ),
            frames: [PendingFrame(capturedAt: at(seconds), offsetMilliseconds: 0)]
        )
    }
    func stamp() throws -> FrameStamp { try database.frameStamp(from: at(10), to: at(20)) }

    try database.moments.insert(
        Moment(
            timestamp: at(0),
            appName: "Notes",
            bundleID: "test.Notes",
            windowTitle: "Synthetic",
            text: "Synthetic planning notes",
            source: .accessibility
        )
    )
    let empty = try stamp()
    #expect(try stamp() == empty)

    try save(12)
    let one = try stamp()
    #expect(one != empty)

    try save(25)
    #expect(try stamp() == one)

    try database.video.deleteFrames(from: at(11), to: at(13))
    try save(15)
    let replaced = try stamp()
    #expect(replaced != one)

    try database.moments.recordAway(from: at(5), to: at(8))
    let away = try stamp()
    #expect(away != replaced)

    try database.moments.insert(
        Moment(
            timestamp: at(14),
            appName: "Mail",
            bundleID: "test.Mail",
            windowTitle: "Synthetic",
            text: "Synthetic reply",
            source: .accessibility
        )
    )
    #expect(try stamp() != away)
}
