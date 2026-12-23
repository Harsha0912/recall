import Foundation
import RecallCore
import RecallEmbeddings
import RecallScreen
import RecallTestSupport
import Testing

@testable import RecallKit
@testable import RecallStorage

private let now = DeleteRig.now
private let start = now - 900

@Test func deletingRecentMinutesRemovesAPageThatStayedOnScreenThroughThem() async throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut recipe", title: "Recipe", at: -2_000)
    try rig.leave("walrus diary entry", from: -960, through: 0)
    try await EmbeddingIndexer(
        database: rig.database,
        engine: HashingEmbeddingEngine(),
        battery: .never
    ).indexAll(now: { now + 3_600 })
    let vectors = try rig.database.embeddings.vectorCount()
    try #require(try rig.database.moments.search("walrus").count == 1)

    let report = try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(report.records.moments == 1)
    #expect(report.summary.hasPrefix("Deleted 1 screen moment,"))
    #expect(try rig.database.moments.search("walrus").isEmpty)
    #expect(try rig.database.embeddings.vectorCount() == vectors - 1)
    #expect(try rig.database.moments.rowID(atOrBefore: now - 950) == nil)
    #expect(try rig.texts() == ["walnut recipe"])
}

@Test func deletingAgainKeepsPagesThatWereReplacedBeforeThePeriod() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut recipe", title: "Recipe", at: -3_000)
    try rig.show("violet garden", title: "Garden", at: -2_000)
    try rig.leave("walrus diary entry", from: -960, through: 0)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 1)
    rig.isReading = false
    for minute in 0..<3 {
        let again = try rig.deleter.deleteLast(minutes: 15, now: now + Double(minute) * 60)
        #expect(again.records.moments == 0)
        #expect(again.summary.hasPrefix("Deleted 0 screen moments,"))
    }
    #expect(try rig.texts() == ["walnut recipe", "violet garden"])

    #expect(try rig.deleter.deleteLast(minutes: 20, now: now).records.moments == 1)
    #expect(try rig.texts() == ["walnut recipe"])
    #expect(try rig.deleter.deleteLast(minutes: 20, now: now).records.moments == 0)
    #expect(try rig.deleter.deleteLast(minutes: 60, now: now).records.moments == 1)
    #expect(try rig.texts().isEmpty)
}

@Test func deletingAgainWhileRecordingKeepsPagesThatWereReplacedBeforeThePeriod() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut recipe", title: "Recipe", at: -3_000)
    try rig.show("violet garden", title: "Garden", at: -2_000)
    try rig.leave("walrus diary entry", from: -960, through: 0)

    for round in 0..<4 {
        let time = Double(round) * 30
        let report = try rig.deleter.deleteLast(minutes: 15, now: now + time)
        #expect(report.records.moments == 1)
        #expect(try rig.texts() == ["walnut recipe", "violet garden"])
        try rig.leave("walrus diary entry", from: round * 30 + 5, through: round * 30 + 25)
    }
}

@Test func aNewPageAfterADeleteIsStillRemovedByTheNextOne() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("violet garden", title: "Garden", at: -2_000)
    try rig.leave("walrus diary entry", from: -960, through: 0)
    try rig.deleter.deleteLast(minutes: 15, now: now)
    try rig.leave("walrus diary entry", from: 10, through: 2_000)

    let report = try rig.deleter.deleteLast(minutes: 15, now: now + 2_000)

    #expect(report.records.moments == 1)
    #expect(try rig.texts() == ["violet garden"])
}

@Test(arguments: [false, true])
func aPageStillOpenAfterADeleteIsRecordedAsNew(captureForgets: Bool) throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.leave("walrus diary entry", from: -960, through: 0)
    if captureForgets { rig.pipeline.forgetLastSaved() }
    try rig.show("walrus diary entry", at: 1)

    try rig.deleter.deleteLast(minutes: 15, now: now + 1)
    #expect(try rig.texts().isEmpty)

    try rig.leave("walrus diary entry", from: 10, through: 100)
    let saved = try rig.database.moments.search("walrus").map(\.moment)
    #expect(saved.map(\.timestamp) == [now + 10])
}

private let paragraph = (0..<60).map { "word\($0)" }.joined(separator: " ")

@Test(arguments: [
    ["walrus diary", "walrus diary\nsecond line", "walrus diary\nsecond line\nthird line"],
    [
        "walrus diary \(paragraph) monday", "walrus diary \(paragraph) tuesday",
        "walrus diary \(paragraph) tuesday and later",
    ],
])
func earlierCopiesOfAnEditedPageGoWithIt(copies: [String]) throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut recipe", title: "Recipe", at: -3_000)
    for (index, copy) in copies.enumerated() {
        try rig.show(copy, at: -1_800 + Double(index) * 300)
    }
    try rig.show(copies[2], at: 0)
    try #require(try rig.database.moments.count() == 4)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 3)
    #expect(try rig.texts() == ["walnut recipe"])
}

@Test func aPageWhoseTitleChangedGoesWithItsEarlierCopy() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walrus diary", title: "Diary", at: -1_000)
    try rig.show("walrus diary", title: "Diary (Edited)", at: -990)
    try rig.show("walrus diary", title: "Diary (Edited)", at: 0)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 2)
    #expect(try rig.texts().isEmpty)
}

private func numbered(_ word: String, _ range: Range<Int>) -> String {
    range.map { "\(word) item\($0)" }.joined(separator: "\n")
}

@Test func aParagraphEditedAsItsTitleChangesLeavesNoOlderCopy() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walrus diary written in one paragraph", at: -1_200)
    try rig.show(
        "walrus diary written in one paragraph and more",
        title: "Diary (Edited)",
        at: -1_190
    )

    try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(try rig.database.moments.search("walrus").isEmpty)
}

@Test func anAddressThatChangesOnTheSamePageLeavesNoOlderCopy() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    let page = "walrus guide\n" + numbered("paragraph", 0..<40)
    try rig.show(page, title: "Guide", url: "https://example.com/guide#one", at: -1_200)
    try rig.show(page, title: "Guide", url: "https://example.com/guide#two", at: -1_100)

    try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(try rig.database.moments.search("walrus").isEmpty)
}

@Test func aSentenceFinishedAfterAPauseLeavesNoOlderCopy() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walrus diary for", at: -1_500)
    try rig.show("walrus diary for monday morning with a long walk by the sea", at: -1_200)

    try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(try rig.database.moments.search("walrus").isEmpty)
}

@Test func aOneLineEditThatChangesTheTitleLeavesNoOlderCopy() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    let top = "walrus diary\nmonday\nsea walk\ntea"
    try rig.show(top + "\nhome", title: "Diary", at: -1_200)
    try rig.show(top + "\nhome by noon", title: "Diary (Edited)", at: -1_190)

    try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(try rig.database.moments.search("walrus").isEmpty)
}

@Test func anEmptyReadBetweenTwoCopiesLeavesNoOlderCopy() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    let page = "walrus diary\nmonday\nsea walk\ntea"
    try rig.show(page, at: -1_400)
    try rig.show("", at: -1_200)
    try rig.show(page, at: -1_100)

    try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(try rig.database.moments.search("walrus").isEmpty)
}

@Test func anEarlierVisitToTheSamePageStays() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walrus diary entry", at: -3_000)
    try rig.show("violet garden", title: "Garden", at: -2_000)
    try rig.show("walrus diary entry", at: -960)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 1)
    #expect(try rig.texts() == ["walrus diary entry", "violet garden"])
}

@Test func aShortDeleteBetweenTwoLongOnesKeepsTheReplacedPage() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("violet garden", title: "Garden", at: -2_000)
    try rig.show("walrus diary entry", at: -960)
    try rig.deleter.deleteLast(minutes: 15, now: now)
    try rig.show("walrus diary entry", at: 10)
    try rig.show("tulip market", title: "Market", at: 60)
    try rig.show("copper kettle", title: "Shop", at: 400)
    try rig.deleter.deleteLast(minutes: 5, now: now + 420)

    try rig.deleter.deleteLast(minutes: 15, now: now + 430)

    #expect(try rig.texts() == ["violet garden"])
}

@Test func shortPagesInTheSameWindowStayOnceReplaced() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("first slide", title: "Slides", at: -1_000)
    try rig.show("second picture", title: "Slides", at: -980)
    try rig.show("third drawing", title: "Slides", at: -960)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 1)
    #expect(try rig.texts() == ["first slide", "second picture"])
}

@Test func onlyTheWindowInFrontWhenThePeriodBeganIsAdded() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut recipe", title: "Recipe", at: -1_800)
    try rig.show("violet garden", title: "Garden", at: -1_500)
    try rig.show("walrus diary entry", at: -1_200)
    try rig.show("tulip market", title: "Market", at: -600)
    try rig.show("violet garden", title: "Garden", at: -300)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 3)
    #expect(try rig.texts() == ["walnut recipe", "violet garden"])
}

@Test func twoDisplaysLoseTheirPicturesFromThePeriodAndKeepOlderOnes() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walrus diary entry", at: -1_200)
    let rowID = try rig.database.moments.rowID(atOrBefore: now - 1_200)
    for display in [UInt32(1), 2] {
        for (offset, length) in [(-1_500.0, 300.0), (-950, 100), (-400, 300)] {
            let segment = try rig.database.video.insertSegment(
                VideoSegment(
                    displayID: display,
                    file: "media/video/day/\(display)\(offset).mp4.enc",
                    startedAt: now + offset,
                    endedAt: now + offset + length,
                    bytes: 1,
                    width: 2,
                    height: 2
                )
            )
            try rig.database.video.insertFrame(
                FrameRecord(
                    capturedAt: now + offset,
                    displayID: display,
                    videoSegmentID: try #require(segment.id),
                    offsetMilliseconds: 0,
                    momentRowID: rowID
                )
            )
        }
    }

    let deleted = try rig.deleter.deleteLast(minutes: 15, now: now).records

    #expect(deleted.moments == 1)
    #expect(deleted.videoSegments.count == 4)
    #expect(deleted.frames == 4)
    let left = try rig.database.video.frames(from: .distantPast, to: .distantFuture)
    #expect(Set(left.map(\.displayID)) == [1, 2])
    #expect(left.allSatisfy { $0.capturedAt == now - 1_500 && $0.momentRowID == rowID })
}

@Test func aClockThatMovedBackDoesNotHideThePageThatWasOpen() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut recipe", title: "Recipe", at: -3_000)
    try rig.show("violet garden", title: "Garden", at: -910)
    try rig.leave("walrus diary entry", from: -1_800, through: 0)

    try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(try rig.texts() == ["walnut recipe", "violet garden"])
}

@Test func aRecordUpdatedAfterTheClockMovedBackIsRemoved() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("walnut recipe", title: "Recipe", at: -3_000)
    try rig.show("violet garden", title: "Garden", at: -2_000)
    try rig.show("walrus diary", at: 600)
    try rig.show("walrus diary entry", at: -1_200)
    let saved = try #require(try rig.database.moments.search("walrus").first?.moment)
    try #require(saved.updatedAt == now - 1_200)

    try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(try rig.database.moments.search("walrus").isEmpty)
    #expect(try rig.database.moments.search("walnut").count == 1)
}

@Test func aBusyDatabaseKeepsThePageUntilTheDeleteIsRetried() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("violet garden", title: "Garden", at: -2_000)
    try rig.leave("walrus diary entry", from: -960, through: 0)
    let other = try rig.secondConnection()
    rig.database.database.setBusyTimeout(milliseconds: 0)
    try other.database.execute("BEGIN IMMEDIATE")

    do {
        try rig.deleter.deleteLast(minutes: 15, now: now)
        Issue.record("A locked database accepted the deletion")
    } catch {
        #expect(BusyRetry.isBusy(error))
    }
    try other.database.execute("COMMIT")
    #expect(try rig.texts().count == 2)

    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 1)
    #expect(try rig.texts() == ["violet garden"])
}

@Test func aDeleteCutShortByACrashCanBeRunAgain() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("violet garden", title: "Garden", at: -2_000)
    try rig.leave("walrus diary entry", from: -960, through: 0)
    let files = try EncryptedFileStore(
        dataDirectory: rig.folder,
        key: DatabaseKey.random(),
        playbackFolder: rig.folder.appendingPathComponent("playback")
    )
    let path = try files.write(
        Data(repeating: 4, count: 4_000),
        kind: .video,
        startedAt: now - 60,
        fileExtension: "mp4"
    )
    let segment = VideoSegment(
        displayID: 1,
        file: path,
        startedAt: now - 60,
        endedAt: now - 50,
        bytes: 4_000,
        width: 2,
        height: 2
    )
    try PendingMediaRows.keep(.video(segment, frames: []), in: files)
    try FileManager.default.setAttributes(
        [.modificationDate: now - 60],
        ofItemAtPath: rig.folder.appendingPathComponent(path).path
    )
    let crashed = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: crashed) }
    var copies = 0
    _ = try rig.database.deleteRecords(
        from: start,
        to: .distantFuture,
        discardPendingIn: MediaFolder(dataDirectory: rig.folder),
        removePending: { url in
            if copies == 0 {
                try? FileManager.default.removeItem(at: crashed)
                try FileManager.default.copyItem(at: rig.folder, to: crashed)
            }
            copies += 1
            return try PendingMediaRows.unlinkPending(url)
        }
    )
    try #require(copies > 0)

    let reopened = try RecallDatabase.open(in: crashed, keyStore: rig.keys)
    #expect(try reopened.moments.count() == 2)
    let report = try RecentDeleter(
        database: reopened,
        mediaFolder: MediaFolder(dataDirectory: crashed)
    ).deleteLast(minutes: 15, now: now)
    #expect(report.records.moments == 0)
    #expect(report.records.mayHaveKeptOpenPage)
    #expect(try reopened.moments.search("walrus").count == 1)
    #expect(try reopened.moments.search("violet").count == 1)
}

@Test func aFailedDeleteLeavesThePageAndCountsNothing() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.leave("walrus diary entry", from: -960, through: 0)
    try rig.database.pins.insert(Pin(time: now - 30, app: "Notes", title: "Diary"))
    try rig.database.database.execute(
        """
        CREATE TEMP TRIGGER stop_delete BEFORE DELETE ON pins
        BEGIN SELECT RAISE(ABORT, 'fixture abort'); END
        """
    )
    #expect(throws: StorageError.self) { try rig.deleter.deleteLast(minutes: 15, now: now) }
    #expect(try rig.database.moments.search("walrus").count == 1)

    try rig.database.database.execute("DROP TRIGGER stop_delete")
    #expect(try rig.deleter.deleteLast(minutes: 15, now: now).records.moments == 1)
}

@Test func aHeldEditCannotBringBackADeletedPage() throws {
    let rig = try DeleteRig(shortestUpdateGap: 100)
    defer { rig.cleanUp() }
    try rig.show("walrus diary", at: -960)
    #expect(try rig.show("walrus diary entry", at: -905) == .held)

    #expect(try rig.appDeleter.deleteLast(minutes: 15, now: now).records.moments == 1)
    try rig.pipeline.finishHeld()
    #expect(try rig.texts().isEmpty)

    rig.isReading = false
    try rig.leave("walrus diary entry", from: 10, through: 40)
    #expect(try rig.database.moments.search("walrus").map(\.moment.timestamp) == [now + 10])
}

@Test(.timeLimit(.minutes(10)))
func aDeleteDuringSavesLeavesNothingFromBeforeIt() async throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("violet garden", title: "Garden", at: -2_000)
    try rig.leave("walrus diary entry", from: -960, through: 0)
    let deleter = rig.appDeleter
    let deleting = Task.detached {
        for _ in 0..<5 { try deleter.deleteLast(minutes: 15, now: now) }
    }
    for tick in 1...200 {
        _ = try? rig.show("walrus diary entry \(tick / 20)", at: Double(tick))
    }
    try await deleting.value
    try rig.show("walrus diary entry last", at: 300)

    let saved = try rig.database.moments.moments(from: .distantPast, to: .distantFuture)
    #expect(saved.first?.text == "violet garden")
    #expect(saved.dropFirst().allSatisfy { $0.timestamp > now })
    #expect(try rig.database.moments.search("last").count == 1)
}

@Test func pinsOfThePageThatStayedOpenGoWithIt() throws {
    let rig = try DeleteRig()
    defer { rig.cleanUp() }
    try rig.show("violet garden", title: "Garden", at: -2_000)
    try rig.database.pins.insert(Pin(time: now - 1_900, app: "Notes", title: "Garden"))
    try rig.leave("walrus diary entry", from: -960, through: 0)
    for offset in [-961.0, -930] {
        try rig.database.pins.insert(Pin(time: now + offset, app: "Notes", title: "Diary"))
    }
    try rig.database.pins.insert(Pin(time: now - 5_000, app: "Notes", title: "Diary"))
    try rig.database.pins.insert(Pin(time: now - 910, app: "Safari", title: "Recipe"))

    let report = try rig.deleter.deleteLast(minutes: 15, now: now)

    #expect(report.records.pins == 2)
    #expect(try rig.database.pins.newest().map(\.title) == ["Recipe", "Garden", "Diary"])
}
