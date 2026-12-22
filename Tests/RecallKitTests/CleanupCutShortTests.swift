import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

enum CleanupCut: CaseIterable, Sendable { case afterTheCopies, afterTheFirstBatch }

private struct Unfinished {
    static let day: TimeInterval = 24 * 60 * 60
    static let count = 20

    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-cleanup-cut-\(UUID().uuidString)")
    let keyStore = InMemoryKeyStore()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let database: RecallDatabase
    let copyFile: String

    var textCutoff: Date { now.addingTimeInterval(-90 * Self.day) }
    var copyCutoff: Date { now.addingTimeInterval(-OwnWindowReview.copyLife(textDays: 90)) }

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: keyStore)
        let files = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
        for index in 0..<Self.count {
            try Self.save("old secret\(index)", daysAgo: 100, at: now, in: database)
        }
        try Self.save("work", daysAgo: 3, at: now, in: database)
        let copy = try Self.save("secret copy", daysAgo: 10, at: now, isCopy: true, in: database)
        try Self.save("fresh copy", daysAgo: 1, at: now, isCopy: true, in: database)
        let start = now.addingTimeInterval(-10 * Self.day)
        copyFile = try files.write(
            Data(repeating: 1, count: 500),
            kind: .video,
            startedAt: start,
            fileExtension: "mp4"
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: folder.appendingPathComponent(copyFile).path
        )
        _ = try database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: copyFile,
                startedAt: start,
                endedAt: start.addingTimeInterval(5),
                bytes: 500,
                width: 2,
                height: 2
            ),
            frames: [PendingFrame(capturedAt: start, offsetMilliseconds: 0)],
            showing: [copy]
        )
    }

    @discardableResult
    static func save(
        _ text: String,
        daysAgo: Double,
        at now: Date,
        isCopy: Bool = false,
        in database: RecallDatabase
    ) throws -> UUID {
        let moment = Moment(
            timestamp: now.addingTimeInterval(-daysAgo * day),
            appName: isCopy ? "Recall" : "Notes",
            bundleID: isCopy ? OwnApp.bundleID : "com.apple.Notes",
            windowTitle: text,
            text: text,
            source: .accessibility
        )
        try database.moments.insert(moment)
        return moment.id
    }

    func stop(_ cut: CleanupCut) throws -> URL {
        struct Stopped: Error {}
        let crashed = folder.deletingLastPathComponent()
            .appendingPathComponent("recall-cleanup-crashed-\(UUID().uuidString)")
        _ = try database.deleteCopiesOfOldText(before: textCutoff, copiesBefore: copyCutoff)
        if cut == .afterTheFirstBatch {
            #expect(throws: Stopped.self) {
                _ = try database.deleteText(startedBefore: textCutoff) { _ in throw Stopped() }
            }
        }
        try FileManager.default.copyItem(at: folder, to: crashed)
        return crashed
    }

    static func titles(_ database: RecallDatabase) throws -> Set<String> {
        Set(
            try database.moments.moments(from: .distantPast, to: .distantFuture)
                .map(\.windowTitle)
        )
    }
}

@Test(arguments: CleanupCut.allCases)
func aCrashBetweenTheCopiesAndTheirTextNeverLeavesACopyBehind(_ cut: CleanupCut) throws {
    let history = try Unfinished()
    defer { try? FileManager.default.removeItem(at: history.folder) }
    let crashed = try history.stop(cut)
    defer { try? FileManager.default.removeItem(at: crashed) }

    let database = try RecallDatabase.open(in: crashed, keyStore: history.keyStore)

    let left = try Unfinished.titles(database)
    let originals = left.filter { $0.hasPrefix("old secret") }.count
    #expect(originals == Unfinished.count - (cut == .afterTheCopies ? 0 : CleanupBatch().size))
    #expect(!left.contains("secret copy"))
    #expect(left.isSuperset(of: ["work", "fresh copy"]))
    #expect(try !database.mediaFilePaths().contains(history.copyFile))
    #expect(database.hasPendingPurge)
    #expect(try database.finishPendingPurge())
    #expect(!database.hasPendingPurge)

    let report = try RetentionJob(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: crashed),
        policy: RetentionPolicy(videoDays: 30, audioDays: 30, textDays: 90)
    ).run(now: history.now)

    #expect(report.textRecords == originals)
    #expect(report.fileErrors.isEmpty)
    #expect(try Unfinished.titles(database) == ["work", "fresh copy"])
    #expect(
        !FileManager.default.fileExists(
            atPath: crashed.appendingPathComponent(history.copyFile).path
        )
    )
    #expect(!database.hasPendingPurge)
}

@Test func anUninterruptedCleanupEndsTheSameWay() throws {
    let history = try Unfinished()
    defer { try? FileManager.default.removeItem(at: history.folder) }

    let report = try RetentionJob(
        database: history.database,
        mediaFolder: MediaFolder(dataDirectory: history.folder),
        policy: RetentionPolicy(videoDays: 30, audioDays: 30, textDays: 90)
    ).run(now: history.now)

    #expect(report.textRecords == Unfinished.count + 1)
    #expect(report.videoSegments.map(\.file) == [history.copyFile])
    #expect(report.frames == 1 && report.filesDeleted == 1)
    #expect(try Unfinished.titles(history.database) == ["work", "fresh copy"])
    #expect(
        !FileManager.default.fileExists(
            atPath: history.folder.appendingPathComponent(history.copyFile).path
        )
    )
    #expect(!history.database.hasPendingPurge)
}

@Test func aCleanupThatFailsAtItsTextHasAlreadyRemovedTheCopiesAndTheirFiles() throws {
    let history = try Unfinished()
    defer { try? FileManager.default.removeItem(at: history.folder) }
    try GoogleDriveSwitch.set(true, in: history.folder)
    let job = RetentionJob(
        database: history.database,
        mediaFolder: MediaFolder(dataDirectory: history.folder),
        policy: RetentionPolicy(videoDays: 30, audioDays: 30, textDays: 90)
    )
    let copy = history.folder.appendingPathComponent(history.copyFile).path
    #expect(FileManager.default.fileExists(atPath: copy))
    try history.database.database.execute(
        """
        CREATE TEMP TRIGGER stop BEFORE DELETE ON moments WHEN old.bundle_id = 'com.apple.Notes'
        BEGIN SELECT RAISE(ABORT, 'stopped'); END
        """
    )

    #expect(throws: (any Error).self) { _ = try job.run(now: history.now) }

    let left = try Unfinished.titles(history.database)
    #expect(left.filter { $0.hasPrefix("old secret") }.count == Unfinished.count)
    #expect(!left.contains("secret copy"))
    #expect(!FileManager.default.fileExists(atPath: copy))
    #expect(try DriveForgetList.loadPending(in: history.folder) == [history.copyFile])
    #expect(history.database.hasPendingPurge)

    try history.database.database.execute("DROP TRIGGER stop")
    #expect(try job.run(now: history.now).textRecords == Unfinished.count)
    #expect(try Unfinished.titles(history.database) == ["work", "fresh copy"])
    #expect(!history.database.hasPendingPurge)
}
