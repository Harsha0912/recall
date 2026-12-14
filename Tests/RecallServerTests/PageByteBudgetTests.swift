import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

private func fullScreens(_ count: Int) -> [RecordEntry] {
    (0..<count).map { index in
        RecordEntry(
            moment: Moment(
                timestamp: Date(timeIntervalSince1970: Double(10_000 - index * 60)),
                appName: "Editor",
                bundleID: "com.example.editor",
                windowTitle: "Notes",
                text: String(repeating: "a", count: 5_000),
                source: .accessibility
            )
        )
    }
}

private func bytes(_ entries: [RecordEntry]) throws -> Int {
    try entries.reduce(0) { $0 + (try ServerJSON.encoder.encode($1).count) }
}

@Test func aTimelinePageStopsAtTheByteBudgetAndPointsToTheRest() throws {
    let all = fullScreens(1_001)
    let page = TimelinePage(newestFirst: all, limit: 1_000, since: .distantPast)

    #expect(try bytes(page.entries) <= RecordEntry.pageByteBudget)
    #expect(try bytes(Array(all.prefix(page.entries.count + 1))) > RecordEntry.pageByteBudget)
    #expect(page.hasMore)
    #expect(page.nextUntil != nil)
}

@Test func aTranscriptPageStopsAtTheByteBudget() throws {
    let all = fullScreens(600).reversed().map { $0 }
    let page = RecordPage(sorted: all, limit: 500)

    #expect(try bytes(page.entries) <= RecordEntry.pageByteBudget)
    #expect(page.hasMore)
    #expect(page.nextSince == all[page.entries.count].startedAt)
}

@Test func aPageAlwaysHoldsAtLeastOneEntry() {
    var one = fullScreens(2)
    one[0].text = String(repeating: "b", count: RecordEntry.pageByteBudget + 1)
    let page = TimelinePage(newestFirst: one, limit: 10, since: .distantPast)

    #expect(page.entries.count == 1)
    #expect(page.hasMore)
}

@Test func aPageNeverEndsInsideASecondSoTheNextPageMovesOn() {
    var all = fullScreens(4)
    for (index, seconds) in [10_000.9, 10_000.4, 10_000.1, 9_000.0].enumerated() {
        all[index].startedAt = Date(timeIntervalSince1970: seconds)
    }
    let page = TimelinePage(newestFirst: all, limit: 10, since: .distantPast)

    #expect(page.entries.count == 3)
    #expect(page.hasMore)
    #expect(page.nextUntil == Date(timeIntervalSince1970: 9_001))
}

@Test func aPageCutByTheLimitLeavesAWholeSecondForTheNextPage() {
    var all = fullScreens(4)
    for (index, seconds) in [10_001.5, 10_000.9, 10_000.4, 10_000.1].enumerated() {
        all[index].startedAt = Date(timeIntervalSince1970: seconds)
        all[index].text = "short"
    }
    let page = TimelinePage(newestFirst: all, limit: 2, since: .distantPast)

    #expect(page.entries.count == 1)
    #expect(page.hasMore)
    #expect(page.nextUntil == Date(timeIntervalSince1970: 10_001))
}

@Test func labelsAndTimesCountTowardThePage() throws {
    let lines = (0..<400).map { index in
        RecordEntry(
            transcript: TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: Double(index)),
                endedAt: Date(timeIntervalSince1970: Double(index) + 0.5),
                speaker: "me",
                text: "ok"
            )
        )
    }
    let page = RecordPage(sorted: lines, limit: 2_000)

    #expect(try bytes(page.entries) <= RecordEntry.pageByteBudget)
    #expect(page.hasMore)
}

@Test func aTranscriptPageCutByTheLimitLeavesAWholeSecondForTheNextPage() throws {
    let lines = [99.5, 100.1, 100.4, 100.9].map { seconds in
        RecordEntry(
            transcript: TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: seconds),
                endedAt: Date(timeIntervalSince1970: seconds + 0.2),
                speaker: "me",
                text: "ok"
            )
        )
    }
    let page = RecordPage(sorted: lines, limit: 3)
    let nextSince = try #require(page.nextSince)
    let nextSecond = nextSince.timeIntervalSince1970.rounded(.down)

    #expect(page.entries.count == 1)
    #expect(page.hasMore)
    #expect(page.entries.allSatisfy { $0.startedAt.timeIntervalSince1970 < nextSecond })
}

@Test func aTimelinePageWithMoreEntriesInOneSecondThanTheLimitStillMovesOn() throws {
    var all = fullScreens(3)
    for (index, seconds) in [100.9, 100.4, 50.0].enumerated() {
        all[index].startedAt = Date(timeIntervalSince1970: seconds)
        all[index].text = "short"
    }
    let page = TimelinePage(newestFirst: all, limit: 1, since: .distantPast)
    let until = try #require(page.nextUntil)

    #expect(page.entries.count == 2)
    #expect(page.hasMore)
    #expect(page.entries.allSatisfy { $0.startedAt >= until })
}

@Test func aTranscriptPageWithMoreLinesInOneSecondThanTheLimitStillMovesOn() throws {
    let lines = [100.1, 100.4, 100.9, 200.0].map { seconds in
        RecordEntry(
            transcript: TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: seconds),
                endedAt: Date(timeIntervalSince1970: seconds + 0.2),
                speaker: "me",
                text: "ok"
            )
        )
    }
    let page = RecordPage(sorted: lines, limit: 1)
    let nextSince = try #require(page.nextSince)
    let nextSecond = nextSince.timeIntervalSince1970.rounded(.down)

    #expect(page.entries.count == 3)
    #expect(page.hasMore)
    #expect(page.entries.allSatisfy { $0.startedAt.timeIntervalSince1970 < nextSecond })
}
