import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

private let fileBytes = 200_000

private struct BudgetFixture {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-budget-tests-\(UUID().uuidString)")
    let database: RecallDatabase
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    }

    func write(_ kind: MediaKind, at date: Date, fileExtension: String) throws -> String {
        let path = media.newRelativePath(kind: kind, date: date, fileExtension: fileExtension)
        let url = try media.url(for: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 7, count: fileBytes).write(to: url)
        return path
    }

    var media: MediaFolder { MediaFolder(dataDirectory: folder) }

    func hoursAgo(_ hours: Double) -> Date {
        now.addingTimeInterval(-hours * 60 * 60)
    }

    func addVideo(hoursAgo hours: Double) throws {
        let start = hoursAgo(hours)
        let path = try write(.video, at: start, fileExtension: "mov")
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: start,
                endedAt: start.addingTimeInterval(300),
                bytes: fileBytes,
                width: 2,
                height: 2
            )
        )
    }

    func addAudio(hoursAgo hours: Double) throws {
        let start = hoursAgo(hours)
        let path = try write(.audio, at: start, fileExtension: "m4a")
        _ = try database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: path,
                startedAt: start,
                endedAt: start.addingTimeInterval(20),
                bytes: fileBytes
            )
        )
    }

    func addMoment(hoursAgo hours: Double, text: String) throws {
        try database.moments.insert(
            Moment(
                timestamp: hoursAgo(hours),
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Untitled",
                text: text,
                source: .accessibility
            )
        )
    }

    func total() throws -> Int64 {
        try StorageUsage.measure(dataDirectory: folder, database: database, now: now).sizes.total
    }

    func run(budget: Int64, deletesOldText: Bool = false) throws -> RetentionReport {
        try RetentionJob(
            database: database,
            mediaFolder: media,
            policy: RetentionPolicy(
                videoDays: 3_650,
                audioDays: 3_650,
                budgetBytes: budget,
                deletesOldTextWhenFull: deletesOldText
            )
        ).run(now: now)
    }
}

@Test func overBudgetDeletesTheOldestVideoFirstAndStopsUnder() throws {
    let fixture = try BudgetFixture()
    for hours in [10.0, 8, 6, 4] {
        try fixture.addVideo(hoursAgo: hours)
        try fixture.addAudio(hoursAgo: hours + 1)
    }
    try fixture.addMoment(hoursAgo: 12, text: "the oldest note about tea")
    let start = try fixture.total()

    let report = try fixture.run(budget: start - Int64(fileBytes) * 5 / 2)

    let budget = try #require(report.budget)
    #expect(budget.videoSegments.map(\.startedAt) == [10.0, 8, 6].map(fixture.hoursAgo))
    #expect(budget.audioSegments.isEmpty)
    #expect(!budget.isOver)
    #expect(try fixture.total() <= start - Int64(fileBytes) * 5 / 2)
    #expect(try fixture.database.moments.count() == 1)
    #expect(fixture.media.bytes(of: .video) == Int64(fileBytes))
}

@Test func whenVideoIsNotEnoughTheOldestAudioGoesNextAndTextStays() throws {
    let fixture = try BudgetFixture()
    for hours in [10.0, 8, 6, 4] {
        try fixture.addVideo(hoursAgo: hours)
        try fixture.addAudio(hoursAgo: hours + 1)
    }
    try fixture.addMoment(hoursAgo: 12, text: "the oldest note about tea")
    let start = try fixture.total()

    let report = try fixture.run(budget: start - Int64(fileBytes) * 11 / 2)

    let budget = try #require(report.budget)
    #expect(budget.videoSegments.count == 4)
    #expect(budget.audioSegments.map(\.startedAt) == [11.0, 9].map(fixture.hoursAgo))
    #expect(fixture.media.bytes(of: .audio) == Int64(fileBytes) * 2)
    #expect(try fixture.database.moments.count() == 1)
    #expect(report.summary.contains("Disk use"))
}

@Test func onlyTextOverBudgetKeepsTheTextAndSaysRecordingContinues() throws {
    let fixture = try BudgetFixture()
    for hour in 0..<200 {
        try fixture.addMoment(
            hoursAgo: Double(200 - hour),
            text: "note \(hour) " + String(repeating: "lorem ipsum \(hour) ", count: 40)
        )
    }

    let report = try fixture.run(budget: 1_000)

    let budget = try #require(report.budget)
    #expect(budget.isOver)
    #expect(budget.textRecords == 0)
    #expect(try fixture.database.moments.count() == 200)
    #expect(budget.summary.contains("Recording continues"))
    #expect(budget.summary.contains("storage.deleteOldTextWhenFull is off"))
    let usage = try StorageUsage.measure(
        dataDirectory: fixture.folder,
        database: fixture.database,
        now: fixture.now
    )
    let lines = usage.lines(budget: 1_000, deletesOldText: false)
    #expect(lines.contains { $0.hasPrefix("Over budget:") && $0.contains("keeps recording") })
}

@Test func theTextSettingDeletesTheOldestTextUntilUnderBudget() throws {
    let fixture = try BudgetFixture()
    for hour in 0..<200 {
        try fixture.addMoment(
            hoursAgo: Double(200 - hour),
            text: "note \(hour) " + String(repeating: "lorem ipsum \(hour) ", count: 40)
        )
    }
    let start = try fixture.total()

    let report = try fixture.run(budget: start / 2, deletesOldText: true)

    let budget = try #require(report.budget)
    #expect(budget.textRecords > 0)
    let left = try fixture.database.moments.moments(from: .distantPast, to: .distantFuture)
    #expect(left.count < 200)
    #expect(left.last?.timestamp == fixture.hoursAgo(1))
    #expect(left.first.map { $0.timestamp > fixture.hoursAgo(200) } == true)
}

@Test func underBudgetDeletesNothing() throws {
    let fixture = try BudgetFixture()
    try fixture.addVideo(hoursAgo: 1)
    try fixture.addAudio(hoursAgo: 1)

    let report = try fixture.run(budget: 1_000_000_000)

    #expect(report.budget?.videoSegments.isEmpty == true)
    #expect(report.budget?.audioSegments.isEmpty == true)
    #expect(fixture.media.bytes(of: .video) == Int64(fileBytes))
}

@Test func sizesAreSplitByStoreAndCountOnlyTheirOwnFiles() throws {
    let fixture = try BudgetFixture()
    try fixture.addVideo(hoursAgo: 2)
    try fixture.addAudio(hoursAgo: 2)
    try fixture.addAudio(hoursAgo: 3)
    try fixture.addMoment(hoursAgo: 2, text: "a short note")

    let usage = try StorageUsage.measure(
        dataDirectory: fixture.folder,
        database: fixture.database,
        now: fixture.now
    )

    #expect(usage.sizes.video == Int64(fileBytes))
    #expect(usage.sizes.audio == Int64(fileBytes) * 2)
    #expect(usage.sizes.text > 0)
    #expect(usage.sizes.vectors > 0)
    let perDay = try #require(usage.perDay)
    #expect(perDay.audio == Int64(fileBytes) * 2 * 24 / 3)
    #expect(perDay.video == Int64(fileBytes) * 24 / 3)
}

@Test func growthNeedsAnHourOfHistory() {
    var recent = RecentRows()
    recent.oldest = Date(timeIntervalSince1970: 1_000)
    recent.videoBytes = 500

    let young = StorageUsage.growth(
        StoreSizes(),
        recent: recent,
        now: Date(timeIntervalSince1970: 1_000 + 1_800)
    )

    #expect(young == nil)
    let usage = StorageUsage(sizes: StoreSizes(text: 1))
    #expect(usage.lines(budget: nil, deletesOldText: false).last?.contains("not enough") == true)
}

@Test func statusLinesShowEachStoreTheTotalAndTheDaysLeft() {
    let usage = StorageUsage(
        sizes: StoreSizes(
            text: 24_100_000,
            vectors: 8_000_000,
            video: 1_200_000_000,
            audio: 300_000_000
        ),
        perDay: StoreSizes(
            text: 3_000_000,
            vectors: 1_000_000,
            video: 850_000_000,
            audio: 46_000_000
        )
    )

    let lines = usage.lines(budget: 50_000_000_000, deletesOldText: false)

    #expect(
        lines == [
            "Disk use:      text 24.1 MB, vectors 8.0 MB, video 1.2 GB, audio 300.0 MB, "
                + "total 1.5 GB of 50.0 GB budget",
            "Growth:        about 900.0 MB a day (text 3.0 MB, vectors 1.0 MB, video 850.0 MB, "
                + "audio 46.0 MB), budget reached in about 53 days",
        ]
    )
}
