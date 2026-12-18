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
    #expect(
        try shared.recentMoments(from: start, to: end, before: nil, limit: 10)
            .map(\.moment.windowTitle) == ["Garden"]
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

private let timed = ShareFilter(intervals: [
    AppHideInterval(bundleID: "com.apple.Notes", start: start, end: end)
])

@Test func timedScreenRulesHideMergedRowsBeforeRankingWithoutHidingSpeech() throws {
    let database = try TempDatabase().openDatabase()
    let lower = start.addingTimeInterval(-10)
    let upper = end.addingTimeInterval(10)
    let before = makeMoment("ledger before", at: lower.timeIntervalSince1970)
    var touching = makeMoment("ledger touching", at: start.timeIntervalSince1970 - 2)
    touching.updatedAt = start
    var spanning = makeMoment("ledger spanning", at: start.timeIntervalSince1970 - 1)
    spanning.updatedAt = upper
    let inside = makeMoment("ledger inside", at: start.timeIntervalSince1970)
    let web = makeMoment("ledger web", bundleID: "COM.APPLE.NOTES.webapp.demo")
    let other = makeMoment("ledger other", bundleID: "com.example.Other")
    let after = makeMoment("ledger after", at: end.timeIntervalSince1970)
    let rows = [before, touching, spanning, inside, web, other, after]
    for row in rows { try database.moments.insert(row) }
    let speech = try database.transcripts.insert(
        TranscriptRecord(stream: .mic, startedAt: start, endedAt: end, text: "ledger speech")
    )
    let shared = database.hiding(timed)
    let visible = [before, other, after]
    let ids = Set(visible.map(\.id))
    #expect(try shared.moments.count() == visible.count)
    #expect(try shared.moments.moments(from: lower, to: upper) == visible)
    #expect(try shared.moments.moments(from: end, to: upper) == [after])
    #expect(try shared.moments.rowID(for: spanning.id) == nil)
    #expect(try shared.moments.rowID(atOrBefore: start) == nil)
    let rowIDs = try rows.compactMap { try database.moments.rowID(for: $0.id) }
    #expect(try Set(shared.moments.moments(rowIDs: rowIDs).values.map(\.id)) == ids)
    for query in ["ledger", "led*"] {
        #expect(try Set(shared.moments.search(query, limit: 3).map(\.moment.id)) == ids)
    }
    let windows = try shared.moments.windowObservations(
        during: [DateInterval(start: lower, end: upper)],
        limit: 3
    )
    #expect(windows.map(\.id) == visible.map(\.id))
    #expect(try shared.transcripts.segments(from: start, to: end) == [speech])
    #expect(try database.moments.search("ledger").count == rows.count)

    let model = "timed-screen"
    let pending = try shared.embeddings.pendingMoments(
        model: model,
        settledBefore: .distantFuture,
        limit: 10
    )
    #expect(Set(pending.map(\.moment.id)) == ids)
    for item in try database.embeddings.pendingMoments(
        model: model,
        settledBefore: .distantFuture,
        limit: 10
    ) {
        try database.embeddings.save([[1, 0]], for: item, model: model)
    }
    var owners = Set<Int64>()
    try shared.embeddings.forEachMomentVector(model: model, filter: VectorFilter()) {
        owners.insert($0.ownerID)
    }
    #expect(owners == Set(pending.map(\.rowID)))
}

@Test func timedScreenRulesCheckCaptureTimeAsWellAsLinkedMomentAndPinTime() throws {
    let database = try TempDatabase().openDatabase()
    let prior = makeMoment("prior", title: "Prior", at: start.timeIntervalSince1970 - 1)
    try database.moments.insert(prior)
    let frame = try #require(try framesByTitle(database)["Prior"])
    let id = try #require(frame.id)
    let shared = database.hiding(timed)
    #expect(try database.video.frame(id: id) == frame)
    #expect(try shared.video.frame(id: id) == nil)
    #expect(try shared.video.frames(from: start, to: end).isEmpty)
    #expect(try shared.moments.rowID(atOrBefore: frame.capturedAt) == nil)
    #expect(try shared.moments.rowID(for: prior.id) != nil)
    var released = frame
    released.id = nil
    released.capturedAt = end
    released.offsetMilliseconds = Int(end.timeIntervalSince(start) * 1_000)
    let saved = try database.video.insertFrame(released)
    #expect(try shared.video.frameCount() == 1)
    #expect(try shared.video.frames(from: start, to: end.addingTimeInterval(1)) == [saved])

    let app = "com.apple.Notes.app.test"
    try database.pins.insert(Pin(time: start, app: "Notes", bundleID: app, title: "Protected"))
    try database.pins.insert(Pin(time: start, app: "Notes", title: "Unknown"))
    try database.pins.insert(Pin(time: end, app: "Notes", bundleID: app, title: "Released"))
    #expect(try shared.pins.newest().map(\.title) == ["Released"])
    #expect(try database.pins.newest().count == 3)
}
