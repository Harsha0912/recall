import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

private struct Cleanup {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-retention-rewrite-\(UUID().uuidString)")
    let keyStore = InMemoryKeyStore()
    let database: RecallDatabase
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: keyStore)
        try save("expired", daysAgo: 100)
        for index in 0..<60 {
            let filler = (0..<150).map { "word\((index * 7_919 + $0 * 104_729) % 90_000)" }
            try save("kept\(index) " + filler.joined(separator: " "), daysAgo: 1)
        }
    }

    private func save(_ text: String, daysAgo: Double) throws {
        let at = now.addingTimeInterval(-daysAgo * 24 * 60 * 60)
        try database.moments.insert(
            Moment(
                timestamp: at,
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Notes",
                text: text,
                source: .accessibility
            )
        )
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: at,
                endedAt: at.addingTimeInterval(4),
                text: "spoken \(text)"
            )
        )
    }

    func saveOldRecordings() throws -> [String] {
        let files = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
        let start = now.addingTimeInterval(-100 * 24 * 60 * 60)
        let end = start.addingTimeInterval(60)
        let audio = try files.write(
            Data("a".utf8),
            kind: .audio,
            startedAt: start,
            fileExtension: "m4a"
        )
        try database.audioSegments.insert(
            AudioSegment(stream: .mic, file: audio, startedAt: start, endedAt: end, bytes: 1)
        )
        let video = try files.write(
            Data("v".utf8),
            kind: .video,
            startedAt: start,
            fileExtension: "mov"
        )
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: video,
                startedAt: start,
                endedAt: end,
                bytes: 1,
                width: 2,
                height: 2
            )
        )
        return [audio, video]
    }

    func run(at date: Date? = nil) throws -> RetentionReport {
        try RetentionJob(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: folder),
            policy: RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 90)
        ).run(now: date ?? now)
    }

    func recordings() throws -> Int {
        let audio = try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
        let video = try database.video.segments(from: .distantPast, to: .distantFuture)
        return audio.count + video.count
    }

    func filesLeft(_ files: [String]) -> Int {
        files.filter {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }.count
    }

    static func pieces(of index: String, in database: RecallDatabase) throws -> Set<Int64> {
        let rows = try database.database.prepare(
            "SELECT DISTINCT id >> 37 FROM \(index)_data WHERE id > 10"
        )
        var pieces: Set<Int64> = []
        while try rows.step() { pieces.insert(rows.int64(at: 0)) }
        return pieces
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func aCleanupWhoseRewriteFailsIsFinishedAtTheNextStart() throws {
    let cleanup = try Cleanup()
    defer { cleanup.remove() }
    let database = cleanup.database
    #expect(try database.purgeDeletedContent())
    #expect(!database.hasPendingPurge)
    try database.database.execute("VACUUM")
    let size = try database.database.prepare("PRAGMA page_count")
    #expect(try size.step())
    let limit = size.int(at: 0) + 8
    try size.reset()
    let before = try Schema.searchIndexes.map { try Cleanup.pieces(of: $0, in: database) }
    try database.database.execute("PRAGMA max_page_count = \(limit)")

    let report = try cleanup.run()

    #expect(report.textRecords == 2)
    #expect(try database.moments.count() == 60)
    #expect(database.hasPendingPurge)

    let restarted = try RecallDatabase.open(in: cleanup.folder, keyStore: cleanup.keyStore)
    #expect(restarted.hasPendingPurge)
    #expect(try restarted.finishPendingPurge())
    #expect(!restarted.hasPendingPurge)
    for (index, old) in zip(Schema.searchIndexes, before) {
        let new = try Cleanup.pieces(of: index, in: restarted)
        #expect(new.count == 1)
        #expect(new.isDisjoint(with: old))
    }
    #expect(try restarted.moments.search("expired").isEmpty)
    #expect(try restarted.moments.search("kept7").count == 1)
}

@Test func aCleanupThatCannotNoteItsRewriteIsRolledBackAndTheNextOneTriesAgain() throws {
    let cleanup = try Cleanup()
    defer { cleanup.remove() }
    let database = cleanup.database
    let files = try cleanup.saveOldRecordings()
    let note = database.purgeMarker
    try FileManager.default.createDirectory(at: note, withIntermediateDirectories: true)
    try Data([1]).write(to: note.appendingPathComponent("file"))
    var schedule = RetentionSchedule()
    #expect(schedule.isDue(now: cleanup.now))
    schedule.markRun(at: cleanup.now)

    #expect(throws: (any Error).self) { try cleanup.run() }

    #expect(try database.moments.search("expired").count == 1)
    #expect(try database.transcripts.search("expired").count == 1)
    #expect(try cleanup.recordings() == 2)
    #expect(cleanup.filesLeft(files) == 2)

    try FileManager.default.removeItem(at: note)
    let next = cleanup.now.addingTimeInterval(6 * 60 * 60)
    #expect(schedule.isDue(now: next))
    let report = try cleanup.run(at: next)
    #expect(report.textRecords == 2)
    #expect(try database.moments.search("expired").isEmpty)
    #expect(try database.transcripts.search("expired").isEmpty)
    #expect(try cleanup.recordings() == 0)
    #expect(cleanup.filesLeft(files) == 0)
    #expect(!database.hasPendingPurge)
}
