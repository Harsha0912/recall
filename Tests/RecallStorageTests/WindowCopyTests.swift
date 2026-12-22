import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let day = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ seconds: TimeInterval) -> Date { day.addingTimeInterval(seconds) }

private func insert(
    _ text: String,
    copy: Bool = false,
    from start: TimeInterval,
    to end: TimeInterval,
    in database: RecallDatabase
) throws {
    try database.moments.insert(
        Moment(
            timestamp: at(start),
            appName: copy ? "Recall" : "Notes",
            bundleID: copy ? OwnApp.bundleID : "com.apple.Notes",
            windowTitle: text,
            text: text,
            source: .accessibility,
            updatedAt: at(end)
        )
    )
}

private func video(
    _ name: String,
    from start: TimeInterval,
    to end: TimeInterval,
    frames: [TimeInterval] = [],
    in database: RecallDatabase
) throws {
    _ = try database.insertVideo(
        VideoSegment(
            displayID: 1,
            file: "media/video/day/\(name).mp4.enc",
            startedAt: at(start),
            endedAt: at(end),
            bytes: 10,
            width: 64,
            height: 36
        ),
        frames: frames.map {
            PendingFrame(capturedAt: at($0), offsetMilliseconds: Int(($0 - start) * 1_000))
        }
    )
}

private func titles(_ database: RecallDatabase) throws -> [String] {
    try database.moments.moments(from: .distantPast, to: .distantFuture).map(\.windowTitle)
}

private func videos(_ database: RecallDatabase) throws -> [String] {
    try database.video.segments(from: .distantPast, to: .distantFuture).map {
        String($0.file.dropFirst("media/video/day/".count).prefix { $0 != "." })
    }
}

@Test func deletingAnOriginalTakesLaterCopiesAndOnlyTheirPictures() throws {
    let database = try TempDatabase().openDatabase()
    try insert("early copy", copy: true, from: 0, to: 20, in: database)
    try insert("original", from: 100, to: 200, in: database)
    try insert("copy", copy: true, from: 1_000, to: 1_030, in: database)
    try insert("later work", from: 1_040, to: 1_100, in: database)
    try video("work", from: 900, to: 1_001, in: database)
    try video("copy", from: 1_002, to: 1_034, frames: [1_002], in: database)
    try video("after", from: 1_034, to: 1_300, in: database)

    let deleted = try database.deleteRecords(from: at(150), to: at(160))

    #expect(try titles(database) == ["early copy", "later work"])
    #expect(try videos(database) == ["work", "after"])
    #expect(deleted.moments == 2)
    #expect(deleted.frames == 1)
    #expect(deleted.copyFiles == ["media/video/day/copy.mp4.enc"])
}

@Test func aCopyMadeBeforeTheDeletedMinutesGoesWithAnOriginalThatReachesThem() throws {
    let database = try TempDatabase().openDatabase()
    try insert("original", from: 0, to: 1_200, in: database)
    try insert("copy", copy: true, from: 600, to: 620, in: database)
    _ = try database.deleteRecords(from: at(900), to: .distantFuture)
    #expect(try titles(database).isEmpty)
}

@Test func deletingNothingKeepsEveryCopy() throws {
    let database = try TempDatabase().openDatabase()
    try insert("original", from: 100, to: 200, in: database)
    try insert("copy", copy: true, from: 1_000, to: 1_030, in: database)
    let deleted = try database.deleteRecords(from: at(300), to: at(400))
    #expect(deleted.moments == 0)
    #expect(try titles(database) == ["original", "copy"])
    #expect(try database.deleteTextWithCopies(before: at(50)).records == 0)
    #expect(try titles(database) == ["original", "copy"])
}

@Test func oldTextThatExpiresTakesItsCopies() throws {
    let database = try TempDatabase().openDatabase()
    try insert("original", from: 0, to: 10, in: database)
    try insert("copy", copy: true, from: 5_000, to: 5_030, in: database)
    try insert("work", from: 6_000, to: 6_010, in: database)
    try video("copy", from: 5_002, to: 5_034, in: database)
    let expired = try database.inTransaction {
        try database.deleteTextWithCopies(before: at(100))
    }
    #expect(expired.records == 2)
    #expect(expired.videoSegments.count == 1)
    #expect(try titles(database) == ["work"])
}

@Test func aFailedDeleteRollsTheCopiesBackToo() throws {
    struct Stop: Error {}
    let database = try TempDatabase().openDatabase()
    try insert("original", from: 0, to: 10, in: database)
    try insert("copy", copy: true, from: 50, to: 60, in: database)
    #expect(throws: Stop.self) {
        try database.inTransaction {
            _ = try database.deleteTextWithCopies(before: at(20))
            throw Stop()
        }
    }
    #expect(try titles(database) == ["original", "copy"])
}

@Test func copiesStayOutOfSearchUnlessRecallIsChosen() throws {
    let database = try TempDatabase().openDatabase()
    try insert("ledger", from: 0, to: 10, in: database)
    try insert("ledger copy", copy: true, from: 100, to: 110, in: database)
    let moments = database.moments
    #expect(try moments.search("ledger").map(\.moment.windowTitle) == ["ledger"])
    #expect(try moments.search("ledg*").map(\.moment.windowTitle) == ["ledger"])
    #expect(
        try moments.search("ledger", app: "Recall").map(\.moment.windowTitle) == ["ledger copy"]
    )
    let latest = try moments.recentMoments(from: at(-1), to: at(200), before: nil, limit: 10)
    #expect(latest.map(\.moment.windowTitle) == ["ledger"])
    let chosen = try moments.recentMoments(
        from: at(-1),
        to: at(200),
        app: "Recall",
        before: nil,
        limit: 10
    )
    #expect(chosen.map(\.moment.windowTitle) == ["ledger copy"])
    #expect(try titles(database) == ["ledger", "ledger copy"])
}

@Test func picturesOfAHiddenCopyAreHiddenEvenWhenTheyLinkToAnotherApp() throws {
    let database = try TempDatabase().openDatabase()
    try insert("work", from: 0, to: 9, in: database)
    try insert("copy", copy: true, from: 100, to: 110, in: database)
    try insert("next", from: 111, to: 160, in: database)
    try video("all", from: 0, to: 200, frames: [5, 105, 110, 150], in: database)
    #expect(try database.video.frameCount() == 4)
    var filter = ShareFilter(bundleIDs: ["com.example.Vault"])
    filter.windowCopiesHiddenThrough = at(500)
    let hidden = try database.hiding(filter).video.frames(from: at(0), to: at(200))
    #expect(hidden.map(\.capturedAt) == [at(5), at(150)])
    filter.windowCopiesHiddenThrough = at(50)
    let shared = try database.hiding(filter).video.frames(from: at(0), to: at(200))
    #expect(shared.count == 4)
}
