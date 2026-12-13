import Foundation
import RecallCore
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

@Test func aTimelinePageStopsAtTheTextBudgetAndPointsToTheRest() {
    let all = fullScreens(1_001)
    let page = TimelinePage(newestFirst: all, limit: 1_000, since: .distantPast)
    let text = page.entries.reduce(0) { $0 + $1.text.count }

    #expect(text <= RecordEntry.pageTextBudget)
    #expect(page.entries.count == RecordEntry.pageTextBudget / RecordEntry.maxTextLength)
    #expect(page.hasMore)
    #expect(page.nextUntil != nil)
}

@Test func aTranscriptPageStopsAtTheTextBudget() {
    let all = fullScreens(600).reversed().map { $0 }
    let page = RecordPage(sorted: all, limit: 500)

    #expect(page.entries.reduce(0) { $0 + $1.text.count } <= RecordEntry.pageTextBudget)
    #expect(page.hasMore)
    #expect(page.nextSince == all[page.entries.count].startedAt)
}

@Test func aPageAlwaysHoldsAtLeastOneEntry() {
    var one = fullScreens(2)
    one[0].text = String(repeating: "b", count: RecordEntry.pageTextBudget + 1)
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
