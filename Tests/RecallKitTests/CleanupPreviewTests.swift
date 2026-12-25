import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

private let gigabyte: Int64 = 1_000_000_000

private struct Preview {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-cleanup-preview-\(UUID().uuidString)")
    let database: RecallDatabase
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: folder.appendingPathComponent(RecallDatabase.fileName).path
        )
    }

    var media: MediaFolder { MediaFolder(dataDirectory: folder) }

    func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    func addText(daysAgo days: Double, app: String = "com.apple.Notes") throws {
        try database.moments.insert(
            Moment(
                timestamp: daysAgo(days),
                appName: app == OwnApp.bundleID ? OwnApp.name : "Notes",
                bundleID: app,
                windowTitle: "Made up",
                text: "made up words from \(days) days ago",
                source: .accessibility
            )
        )
    }

    func writeVideo(at start: Date, bytes: Int64) throws -> (path: String, url: URL) {
        let path = media.newRelativePath(kind: .video, date: start, fileExtension: "mov")
        let url = try media.url(for: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writeEmpty(url, bytes: bytes)
        return (path, url)
    }

    func writeEmpty(_ url: URL, bytes: Int64) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(bytes))
        try file.close()
    }

    func addEarlierVideo(bytes: Int64) throws -> URL {
        let made = Date(timeIntervalSince1970: 1_690_000_000)
        let url = try writeVideo(at: made, bytes: bytes).url
        try FileManager.default.setAttributes(
            [.creationDate: made, .modificationDate: made],
            ofItemAtPath: url.path
        )
        return url
    }

    @discardableResult
    func addVideo(daysAgo days: Double, bytes: Int64 = 200_000) throws -> URL {
        let start = daysAgo(days)
        let (path, url) = try writeVideo(at: start, bytes: bytes)
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: start,
                endedAt: start.addingTimeInterval(300),
                bytes: Int(bytes),
                width: 2,
                height: 2
            )
        )
        return url
    }

    func addCopy(daysAgo days: Double, bytes: Int64) throws -> String {
        let name = "recall.db-backup-" + backupStamp(daysAgo(days))
        try writeEmpty(folder.appendingPathComponent(name), bytes: bytes)
        return name
    }

    func copies() -> [String] { DatabaseUpgrade.backups(in: folder).map(\.name) }

    func sizes() throws -> StoreSizes {
        try database.purgeDeletedContent(textDeleted: false)
        return try StorageUsage.measure(dataDirectory: folder, database: database, now: now).sizes
    }

    func job(
        budget: Int64?,
        videoDays: Int = 3_650,
        textDays: Int? = nil,
        free: (@Sendable () -> Int64)? = nil
    ) -> RetentionJob {
        RetentionJob(
            database: database,
            mediaFolder: media,
            policy: RetentionPolicy(
                videoDays: videoDays,
                audioDays: 3_650,
                textDays: textDays,
                budgetBytes: budget,
                fitsFreeSpace: free != nil
            ),
            freeSpace: { _ in free?() }
        )
    }
}

@Test(arguments: [true, false])
func thePreviewCountsRecallsOwnWindowsThatGoWithOldText(hasOldText: Bool) throws {
    let preview = try Preview()
    defer { preview.remove() }
    if hasOldText { try preview.addText(daysAgo: 91) }
    try preview.addText(daysAgo: 20)
    for days in [3.0, 10, 20, 30, 35, 40] {
        try preview.addText(daysAgo: days, app: OwnApp.bundleID)
    }
    let job = preview.job(budget: nil, textDays: 90)

    let dry = try job.run(now: preview.now, dryRun: true)
    let asked = try job.oldRecordings(now: preview.now)
    let real = try job.run(now: preview.now)

    #expect(real.textRecords == (hasOldText ? 6 : 0))
    #expect(dry.textRecords == real.textRecords)
    #expect(asked.texts == real.textRecords)
}

@Test(arguments: [true, false])
func thePreviewLeavesOutCopiesTheAgeLimitAlreadyRemoves(newerFits: Bool) throws {
    let preview = try Preview()
    defer { preview.remove() }
    try preview.addVideo(daysAgo: 5)
    let start = try preview.sizes().total
    let old = try preview.addCopy(daysAgo: 8, bytes: 500_000)
    let newer = try preview.addCopy(daysAgo: 2, bytes: 300_000)
    let job = preview.job(budget: start + (newerFits ? 400_000 : 100_000))

    let dry = try job.run(now: preview.now, dryRun: true)
    let asked = try job.oldRecordings(now: preview.now)
    let real = try job.run(now: preview.now)

    #expect(real.backups == [old])
    #expect(real.budget?.backups == (newerFits ? [] : [newer]))
    #expect(preview.copies() == (newerFits ? [newer] : []))
    #expect(dry.backups == real.backups)
    #expect(dry.budget?.backups == real.budget?.backups)
    let planned = try #require(dry.budget?.before)
    let measured = try #require(real.budget?.before)
    #expect(abs(planned - measured) < 100_000)
    #expect(dry.budget?.videoSegments.isEmpty == true)
    #expect(asked.databaseCopies == (newerFits ? 1 : 2))
}

private enum GoesByAge: CaseIterable {
    case copy, recording, earlierRecording
}

@Test(arguments: GoesByAge.allCases, [2, 5] as [Int64])
private func thePreviewCountsTheSpaceThatAgeFreesFirst(old: GoesByAge, newer: Int64) throws {
    let preview = try Preview()
    defer { preview.remove() }
    let first: URL
    switch old {
    case .copy:
        let name = try preview.addCopy(daysAgo: 8, bytes: 8 * gigabyte)
        first = preview.folder.appendingPathComponent(name)
    case .recording:
        first = try preview.addVideo(daysAgo: 20, bytes: 8 * gigabyte)
    case .earlierRecording:
        first = try preview.addEarlierVideo(bytes: 8 * gigabyte)
    }
    let copy = try preview.addCopy(daysAgo: 2, bytes: newer * gigabyte)
    let job = preview.job(budget: 50 * gigabyte, videoDays: 14) {
        FileManager.default.fileExists(atPath: first.path) ? 4 * gigabyte : 12 * gigabyte
    }

    let dry = try #require(try job.run(now: preview.now, dryRun: true).budget)
    let real = try #require(try job.run(now: preview.now).budget)

    #expect(!FileManager.default.fileExists(atPath: first.path))
    #expect(real.backups == (newer == 2 ? [] : [copy]))
    #expect(dry.backups == real.backups)
}

@Test(arguments: [true, false])
func aSizeThatCannotBeMeasuredIsNotCalledZero(dryRun: Bool) throws {
    let preview = try Preview()
    defer { preview.remove() }
    let budget = StorageBudget(
        database: preview.database,
        mediaFolder: preview.media,
        budget: 50 * gigabyte,
        deletesOldText: false
    )
    func report() -> BudgetReport {
        dryRun
            ? budget.dryRun(now: preview.now, leaving: StorageBudget.Leaving())
            : budget.enforce(now: preview.now)
    }
    #expect(!report().couldNotMeasure)

    let storage = preview.database.database
    try storage.locked {
        try storage.execute("CREATE TEMP TABLE audio_segments (missing_columns INTEGER)")
    }
    let unmeasured = report()

    #expect(unmeasured.couldNotMeasure)
    #expect(unmeasured.summary.contains("Disk use could not be measured"))
    #expect(!unmeasured.summary.contains("within"))
    #expect(!unmeasured.summary.contains("0.0 MB"))
}

@Test func aSizeLostPartwayIsLeftOut() {
    var report = BudgetReport(
        budget: 50 * gigabyte,
        before: 53 * gigabyte,
        after: 0,
        deletesOldText: false
    )
    report.textRecords = 1
    report.errors = ["made up error"]

    #expect(report.couldNotMeasure)
    #expect(report.summary.contains("1 text records"))
    #expect(!report.summary.contains("0.0 MB"))
    #expect(report.summary.contains("It ran into an error: made up error."))
}
