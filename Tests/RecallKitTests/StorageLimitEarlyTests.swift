import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

@Test func anEarlyCleanupLeavesTheAutomaticLimitAlone() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-storage-limit-early-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let media = MediaFolder(dataDirectory: folder)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    for day in 0..<13 {
        let date = now.addingTimeInterval(-Double(day) * 86_400 - 3_600)
        let path = media.newRelativePath(kind: .video, date: date, fileExtension: "mov")
        let url = try media.url(for: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 2_800_000_000)
        try file.close()
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1, file: path, startedAt: date, endedAt: date.addingTimeInterval(300),
                bytes: 2_800_000_000, width: 2, height: 2
            )
        )
    }
    let policy = RetentionPolicy.resolve(
        config: RecallConfig(dataDirectory: folder, transcriptionTier: .heavy), hardware: .heavy
    )
    var job = RetentionJob(
        database: database, mediaFolder: media, policy: policy, freeSpace: { _ in 1_000_000_000 }
    )
    job.kind = .early
    _ = try job.run(now: now)
    let early = try database.video.segments(from: .distantPast, to: .distantFuture).count
    job.kind = .regular
    let report = try job.run(now: now)
    let regular = try database.video.segments(from: .distantPast, to: .distantFuture).count
    print("LIMIT early cleanup: 13 videos before, \(early) after an early one, \(regular) after a regular one")
    print("LIMIT early cleanup: report: \(report.summary)")
    #expect(early == 13)
}
