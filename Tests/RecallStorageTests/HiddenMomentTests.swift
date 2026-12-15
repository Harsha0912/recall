import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let start = Date(timeIntervalSince1970: 1_799_999_000)
private let end = Date(timeIntervalSince1970: 1_800_001_000)

private func seeded() throws -> RecallDatabase {
    let database = try TempDatabase().openDatabase()
    try database.moments.insert(makeMoment("ledger garden", title: "Garden"))
    try database.moments.insert(
        makeMoment("ledger vault", app: "Vault", bundleID: "com.example.Vault", title: "Vault")
    )
    try database.moments.insert(
        makeMoment(
            "ledger bank",
            app: "Safari",
            bundleID: "com.apple.Safari",
            title: "Bank",
            url: "https://www.bank.example/statement"
        )
    )
    return database
}

private let filter = ShareFilter(bundleIDs: ["com.example.Vault"], hosts: ["bank.example"])

@Test func everyMomentReadLeavesOutHiddenAppsAndSites() throws {
    let database = try seeded()
    let shared = database.hiding(filter).moments

    #expect(try shared.search("ledger").map(\.moment.windowTitle) == ["Garden"])
    #expect(try shared.search("led*").map(\.moment.windowTitle) == ["Garden"])
    #expect(try shared.search("ledger", app: "Vault").isEmpty)
    #expect(try shared.moments(from: start, to: end).map(\.windowTitle) == ["Garden"])
    #expect(
        try shared.recentMoments(from: start, to: end, limit: 10).map(\.windowTitle) == ["Garden"]
    )
    #expect(try shared.newestMoments(since: start, limit: 10).map(\.windowTitle) == ["Garden"])
    #expect(try shared.moments(rowIDs: Array(1...10)).values.map(\.windowTitle) == ["Garden"])
    #expect(try shared.windowVisits(from: start, to: end, limit: 10).map(\.app) == ["Notes"])
    #expect(try shared.pageAddresses(from: start, to: end, limit: 10).isEmpty)
    #expect(try shared.appNames(limit: 10) == ["Notes"])
    #expect(try shared.appCount(from: start, to: end) == 1)
}

@Test func theUnfilteredStoreStillSeesEverything() throws {
    let database = try seeded()
    _ = database.hiding(filter)

    #expect(try database.moments.search("ledger").count == 3)
    #expect(try database.moments.moments(from: start, to: end).count == 3)
    #expect(try database.hiding(ShareFilter()).moments.search("ledger").count == 3)
}

@Test func aQuoteInAHiddenEntryCannotBreakTheQuery() throws {
    let database = try seeded()
    let quoted = ShareFilter(bundleIDs: ["com.example.Vault' OR '1'='1"], hosts: ["x'); --"])

    #expect(try database.hiding(quoted).moments.search("ledger").count == 3)
}

private func framesByTitle(_ database: RecallDatabase) throws -> [String: FrameRecord] {
    let segment = try database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: "media/video/day/hidden.mov.enc",
            startedAt: start,
            endedAt: end,
            bytes: 1_000,
            width: 1_920,
            height: 1_080
        )
    )
    let segmentID = try #require(segment.id)
    let moments = try database.moments.moments(rowIDs: Array(1...10))
    var links: [(String, Int64?)] = moments.map { ($0.value.windowTitle, Optional($0.key)) }
    links.append(("none", nil))
    var frames: [String: FrameRecord] = [:]
    for (index, link) in links.sorted(by: { $0.0 < $1.0 }).enumerated() {
        frames[link.0] = try database.video.insertFrame(
            FrameRecord(
                capturedAt: start.addingTimeInterval(Double(index + 1) * 10),
                displayID: 1,
                videoSegmentID: segmentID,
                offsetMilliseconds: (index + 1) * 10_000,
                momentRowID: link.1
            )
        )
    }
    return frames
}

@Test func framesShowOnlyWhenTheirMomentIsShown() throws {
    let database = try seeded()
    let frames = try framesByTitle(database)
    let video = database.hiding(filter).video
    let garden = try #require(frames["Garden"])
    let vault = try #require(frames["Vault"])
    let vaultID = try #require(vault.id)

    #expect(try video.frames(from: start, to: end, displayID: nil, limit: 10) == [garden])
    #expect(try video.frame(id: vaultID) == nil)
    #expect(try video.frame(nearest: vault.capturedAt) == garden)
    #expect(try database.video.frames(from: start, to: end).count == 4)
    #expect(try database.hiding(ShareFilter()).video.frames(from: start, to: end).count == 4)
}
