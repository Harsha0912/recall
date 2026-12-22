import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let day = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ seconds: TimeInterval) -> Date { day.addingTimeInterval(seconds) }

@discardableResult
private func insert(
    _ text: String,
    copy: Bool = false,
    from start: TimeInterval,
    to end: TimeInterval,
    in database: RecallDatabase
) throws -> UUID {
    let moment = Moment(
        timestamp: at(start),
        appName: copy ? "Recall" : "Notes",
        bundleID: copy ? OwnApp.bundleID : "com.apple.Notes",
        windowTitle: text,
        text: text,
        source: .accessibility,
        updatedAt: at(end)
    )
    try database.moments.insert(moment)
    return moment.id
}

private func segment(
    _ name: String,
    display: UInt32 = 1,
    from start: TimeInterval,
    to end: TimeInterval
) -> VideoSegment {
    VideoSegment(
        displayID: display,
        file: "media/video/day/\(name).mp4.enc",
        startedAt: at(start),
        endedAt: at(end),
        bytes: 10,
        width: 64,
        height: 36
    )
}

private func video(
    _ name: String,
    display: UInt32 = 1,
    from start: TimeInterval,
    to end: TimeInterval,
    frames: [TimeInterval] = [],
    showing copies: [UUID] = [],
    in database: RecallDatabase
) throws {
    _ = try database.insertVideo(
        segment(name, display: display, from: start, to: end),
        frames: frames.map {
            PendingFrame(capturedAt: at($0), offsetMilliseconds: Int(($0 - start) * 1_000))
        },
        showing: copies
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
    let early = try insert("early copy", copy: true, from: 0, to: 20, in: database)
    try insert("original", from: 100, to: 200, in: database)
    try insert("work", from: 900, to: 990, in: database)
    let copy = try insert("copy", copy: true, from: 1_000, to: 1_030, in: database)
    try insert("later work", from: 1_040, to: 1_100, in: database)
    try video("early", from: 1, to: 20, frames: [1], showing: [early], in: database)
    try video("work", from: 900, to: 1_001, frames: [900, 1_000], in: database)
    try video("copy", from: 1_002, to: 1_034, frames: [1_002], showing: [copy], in: database)
    try video("other", display: 2, from: 1_002, to: 1_034, frames: [1_002, 1_030], in: database)
    try video("after", from: 1_034, to: 1_300, frames: [1_034], in: database)

    let deleted = try database.deleteRecords(from: at(150), to: at(160))

    #expect(try titles(database) == ["early copy", "work", "later work"])
    #expect(try videos(database).sorted() == ["after", "early", "other", "work"])
    #expect(deleted.moments == 2)
    #expect(deleted.frames == 1)
    #expect(deleted.copyFiles == ["media/video/day/copy.mp4.enc"])
}

@Test func aCopyTouchedByADeleteTakesAllOfItsVideo() throws {
    let database = try TempDatabase().openDatabase()
    let copy = try insert("copy", copy: true, from: 0, to: 60, in: database)
    try video("first", from: 0, to: 30, frames: [0, 29], showing: [copy], in: database)
    try video("second", from: 30, to: 60, frames: [31], showing: [copy], in: database)
    try video("other", display: 2, from: 0, to: 40, frames: [1], in: database)
    _ = try database.deleteRecords(from: at(55), to: at(58))
    #expect(try titles(database).isEmpty)
    #expect(try videos(database) == ["other"])
}

@Test func videoOfADeletedCopyIsRefusedWhenItArrivesLate() throws {
    let database = try TempDatabase().openDatabase()
    let first = try insert("copy", copy: true, from: 0, to: 60, in: database)
    let second = try insert("copy", copy: true, from: 58, to: 90, in: database)
    try video("kept", from: 0, to: 90, frames: [57, 59], showing: [second, first], in: database)
    let links = try database.video.frames(from: at(0), to: at(90)).map(\.momentRowID)
    #expect(
        try links == [first, second].map { try database.moments.rowID(for: $0) }
    )
    let original = try insert("original", from: 10, to: 20, in: database)
    #expect(throws: WindowCopyGone.self) {
        try video("wrong", from: 0, to: 5, frames: [1], showing: [original], in: database)
    }
    _ = try database.deleteRecords(from: at(10), to: at(20))
    #expect(throws: WindowCopyGone.self) {
        try video("late", from: 61, to: 90, frames: [61], showing: [first, second], in: database)
    }
    #expect(try videos(database).isEmpty)
    #expect(try database.video.frameCount() == 0)
}

@Test func withoutCopiesDeletingExpiringAndLinkingWorkAsBefore() throws {
    let database = try TempDatabase().openDatabase()
    try insert("old", from: 0, to: 10, in: database)
    try insert("kept", from: 100, to: 110, in: database)
    try insert("asked", from: 200, to: 210, in: database)
    try insert("later", from: 300, to: 310, in: database)
    try video("old", from: 0, to: 10, frames: [1], in: database)
    try video("later", from: 298, to: 320, frames: [298, 299, 311], in: database)
    try video("other", display: 2, from: 298, to: 320, frames: [299], in: database)
    for time in [1.0, 298, 299, 311] {
        #expect(
            try database.moments.rowID(atOrBefore: at(time + 2))
                == database.moments.originalRowID(atOrBefore: at(time + 2))
        )
    }
    for frame in try database.video.frames(from: at(0), to: at(400)) {
        #expect(
            try frame.momentRowID
                == database.moments.rowID(atOrBefore: frame.capturedAt.addingTimeInterval(2))
        )
    }
    let deleted = try database.deleteRecords(from: at(200), to: at(210))
    #expect(deleted.moments == 1)
    #expect(deleted.videoSegments.isEmpty)
    #expect(deleted.copyFiles.isEmpty)
    let expired = try database.deleteTextWithCopies(before: at(50), copiesBefore: .distantFuture)
    #expect(expired.records == 1)
    #expect(expired.videoSegments.isEmpty)
    #expect(try titles(database) == ["kept", "later"])
    #expect(try videos(database).sorted() == ["later", "old", "other"])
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
    #expect(try database.deleteTextWithCopies(before: at(50), copiesBefore: at(9_000)).records == 0)
    #expect(try titles(database) == ["original", "copy"])
}

@Test func oldTextThatExpiresTakesItsCopies() throws {
    let database = try TempDatabase().openDatabase()
    try insert("original", from: 0, to: 10, in: database)
    let copy = try insert("copy", copy: true, from: 5_000, to: 5_030, in: database)
    try insert("new copy", copy: true, from: 8_000, to: 8_030, in: database)
    try insert("work", from: 6_000, to: 6_010, in: database)
    try video("copy", from: 5_002, to: 5_034, frames: [5_002], showing: [copy], in: database)
    try video("other", display: 2, from: 5_002, to: 5_034, frames: [5_002], in: database)
    let expired = try database.inTransaction {
        try database.deleteTextWithCopies(before: at(100), copiesBefore: at(7_000))
    }
    #expect(expired.records == 2)
    #expect(expired.videoSegments.map(\.file) == ["media/video/day/copy.mp4.enc"])
    #expect(try videos(database) == ["other"])
    #expect(try titles(database) == ["work", "new copy"])
}

@Test func aFailedDeleteRollsTheCopiesBackToo() throws {
    struct Stop: Error {}
    let database = try TempDatabase().openDatabase()
    try insert("original", from: 0, to: 10, in: database)
    try insert("copy", copy: true, from: 50, to: 60, in: database)
    #expect(throws: Stop.self) {
        try database.inTransaction {
            _ = try database.deleteTextWithCopies(before: at(20), copiesBefore: at(70))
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

@Test func picturesOfAHiddenCopyAreHiddenAndOtherPicturesAreNot() throws {
    let database = try TempDatabase().openDatabase()
    try insert("work", from: 0, to: 9, in: database)
    let copy = try insert("copy", copy: true, from: 100, to: 110, in: database)
    try insert("next", from: 111, to: 160, in: database)
    try video("copy", from: 101, to: 112, frames: [105, 110], showing: [copy], in: database)
    try video("other", display: 2, from: 0, to: 200, frames: [5, 105, 150], in: database)
    var filter = ShareFilter(bundleIDs: ["com.example.Vault"])
    filter.windowCopiesHiddenThrough = at(500)
    let hidden = try database.hiding(filter).video.frames(from: at(0), to: at(200))
    #expect(hidden.map(\.capturedAt) == [at(5), at(105), at(150)])
    #expect(hidden.allSatisfy { $0.displayID == 2 })
    filter.windowCopiesHiddenThrough = at(50)
    let shared = try database.hiding(filter).video.frames(from: at(0), to: at(200))
    #expect(shared.count == 5)
}

@Test func unsavedMicCallAndScreenFilesOutsideTheDeletedMinutesStay() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let media = MediaFolder(dataDirectory: folder)
    try manager.createDirectory(at: media.root, withIntermediateDirectories: true)
    try insert("original", from: 100, to: 200, in: database)
    try insert("copy", copy: true, from: 1_000, to: 1_030, in: database)
    var unsaved: [URL] = []
    for name in ["mic.m4a", "call.m4a", "screen.mp4"] {
        let payload = media.root.appendingPathComponent("\(name).enc")
        let stem = String(name.prefix { $0 != "." })
        let sidecar = media.root.appendingPathComponent(".\(stem).row")
        for file in [payload, sidecar] {
            try Data([1]).write(to: file)
            try manager.setAttributes([.modificationDate: at(1_015)], ofItemAtPath: file.path)
            unsaved.append(file)
        }
    }
    let deleted = try database.deleteRecords(
        from: at(150),
        to: at(160),
        discardPendingIn: media
    )
    #expect(deleted.moments == 2)
    #expect(deleted.pendingFilesDeleted == 0)
    #expect(unsaved.allSatisfy { manager.fileExists(atPath: $0.path) })
    let whole = try database.deleteRecords(
        from: at(1_000),
        to: at(1_020),
        discardPendingIn: media
    )
    #expect(whole.pendingFilesDeleted == 6)
}

@Test func aClockMovedBackBeforeAHideCannotShowEarlierCopies() throws {
    let database = try TempDatabase().openDatabase()
    try insert("work", from: 0, to: 10, in: database)
    try insert("before", copy: true, from: 7_000, to: 7_030, in: database)
    #expect(try database.copiesHidden(through: at(3_600), now: at(3_600)) == at(7_000))
    try insert("clock back", from: 3_500, to: 3_510, in: database)
    #expect(try database.copiesHidden(through: at(3_600), now: at(9_000)) == at(7_000))
    try insert("after", copy: true, from: 3_700, to: 3_730, in: database)
    try insert("later", copy: true, from: 8_000, to: 8_030, in: database)
    #expect(try database.copiesHidden(through: at(3_600), now: at(9_000)) == at(7_000))

    var filter = ShareFilter(bundleIDs: ["com.example.Vault"])
    filter.windowCopiesHiddenThrough = at(3_600)
    let shared = database.hiding(filter)
    #expect(try titles(shared) == ["work", "clock back", "later"])
}

@Test func aClockMovedBackIsNoticedFromTheFirstThingSavedAfterTheHide() throws {
    let database = try TempDatabase().openDatabase()
    try insert("work", from: 0, to: 10, in: database)
    try insert("before", copy: true, from: 7_000, to: 7_030, in: database)
    try insert("much later", from: 5_000, to: 5_010, in: database)
    #expect(try database.copiesHidden(through: at(3_600), now: at(9_000)) == at(7_000))
}

@Test func aSteadyClockHidesOnlyWhatCameBeforeTheChange() throws {
    let database = try TempDatabase().openDatabase()
    #expect(try database.copiesHidden(through: at(50), now: at(900)) == at(50))
    try insert("before", copy: true, from: 10, to: 20, in: database)
    try insert("work", from: 40, to: 45, in: database)
    try insert("after", copy: true, from: 55, to: 70, in: database)
    try insert("more", from: 71, to: 80, in: database)
    try insert("later", copy: true, from: 500, to: 520, in: database)
    #expect(try database.copiesHidden(through: at(50), now: at(900)) == at(50))
}
