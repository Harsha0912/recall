import Foundation
import RecallKit
import Testing

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func search(_ query: String, daysAgo: Double = 0) -> (query: String, date: Date) {
    (query: query, date: now.addingTimeInterval(-daysAgo * ReadingRanker.secondsPerDay))
}

private func labels(_ clusters: [ReadingCluster]) -> [String] {
    clusters.map(\.label)
}

@Test func readingRankerJoinsQueriesThatShareMostWords() {
    let searches = [
        search("swift concurrency actors", daysAgo: 1),
        search("swift actors concurrency tutorial"),
    ]
    let clusters = ReadingRanker.rank(searches, now: now)
    let expected = ["swift actors concurrency tutorial", "swift concurrency actors"]

    #expect(clusters.count == 1)
    #expect(clusters.first?.queries == expected)
    #expect(clusters.first?.label == "swift actors concurrency tutorial")
    #expect(clusters.first?.count == 2)
    #expect(clusters.first?.lastSearched == now)
}

@Test func readingRankerKeepsUnrelatedQueriesApart() {
    let searches = [
        search("swift concurrency actors"),
        search("banana bread recipe"),
        search("kayak paddle length"),
        search("swift ui layout"),
    ]
    let clusters = ReadingRanker.rank(searches, now: now)

    #expect(clusters.count == 4)
    #expect(clusters.allSatisfy { $0.count == 1 && $0.queries.count == 1 })
}

@Test func readingRankerStemsWordsSoFormsOfAWordMatch() {
    #expect(ReadingRanker.tokens(in: "running shoes") == ["run", "shoe"])
    #expect(ReadingRanker.tokens(in: "run shoe") == ["run", "shoe"])
    #expect(ReadingRanker.tokens(in: "Swift STRINGS") == ["swift", "string"])
    #expect(ReadingRanker.tokens(in: "matches tested") == ["match", "test"])

    let clusters = ReadingRanker.rank(
        [search("running shoes", daysAgo: 1), search("run shoe")],
        now: now
    )

    #expect(clusters.count == 1)
    #expect(clusters.first?.queries == ["run shoe", "running shoes"])
}

@Test func readingRankerLetsARecentClusterOutrankAnOlderLargerOne() throws {
    let old = [
        search("kayak paddle", daysAgo: 9),
        search("kayak paddle", daysAgo: 9),
        search("kayak paddle", daysAgo: 9),
    ]
    let recent = search("sourdough starter", daysAgo: 1.5)
    let clusters = ReadingRanker.rank(old + [recent], now: now)

    try #require(clusters.count == 2)
    #expect(labels(clusters) == ["sourdough starter", "kayak paddle"])
    #expect(abs(clusters[0].score - 0.707_106_78) < 0.000_001)
    #expect(abs(clusters[1].score - 0.375) < 0.000_001)
    #expect(clusters[1].count == 3)
    #expect(clusters[1].queries == ["kayak paddle"])

    let fresher = old.map { search($0.query, daysAgo: 3) }
    let flipped = ReadingRanker.rank(fresher + [recent], now: now)

    try #require(flipped.count == 2)
    #expect(labels(flipped) == ["kayak paddle", "sourdough starter"])
    #expect(abs(flipped[0].score - 1.5) < 0.000_001)
}

@Test func readingRankerCountsAFutureSearchAsNow() {
    let clusters = ReadingRanker.rank([search("kayak paddle", daysAgo: -2)], now: now)

    #expect(abs((clusters.first?.score ?? 0) - 1) < 0.000_001)
}

@Test func readingRankerDropsStopwordOnlyQueries() {
    let searches = [
        search("how to do the"),
        search("what is it"),
        search("a"),
        search("swift actors", daysAgo: 1),
    ]
    let clusters = ReadingRanker.rank(searches, now: now)

    #expect(labels(clusters) == ["swift actors"])
    #expect(clusters.first?.count == 1)
    #expect(ReadingRanker.tokens(in: "how to do the").isEmpty)
}

@Test func readingRankerReturnsNothingForNoSearches() {
    #expect(ReadingRanker.rank([], now: now).isEmpty)
}

@Test func readingRankerAppliesTheLimit() {
    let searches = (0..<12).map { search("item\($0)", daysAgo: Double($0)) }
    let all = ReadingRanker.rank(searches, now: now)
    let firstThree = ReadingRanker.rank(searches, now: now, limit: 3)

    #expect(all.count == ReadingRanker.defaultLimit)
    #expect(labels(firstThree) == ["item0", "item1", "item2"])
    #expect(ReadingRanker.rank(searches, now: now, limit: 0).isEmpty)
}

@Test func readingRankerBreaksTiesTheSameWayEveryTime() {
    let pair = [search("zebra stripes", daysAgo: 1), search("apple pie", daysAgo: 1)]
    let byLabel = ["apple pie", "zebra stripes"]

    #expect(labels(ReadingRanker.rank(pair, now: now)) == byLabel)
    #expect(labels(ReadingRanker.rank(Array(pair.reversed()), now: now)) == byLabel)

    let sameDay = [search("swift actors", daysAgo: 1), search("actors swift", daysAgo: 1)]
    let joined = ReadingRanker.rank(sameDay, now: now)
    let joinedReversed = ReadingRanker.rank(Array(sameDay.reversed()), now: now)

    #expect(joined.first?.label == "actors swift")
    #expect(joinedReversed.first?.label == "actors swift")
    #expect(joined.first?.queries == ["actors swift", "swift actors"])
    #expect(joined == joinedReversed)

    let newer = [search("swift actors", daysAgo: 2), search("actors swift", daysAgo: 1)]

    #expect(ReadingRanker.rank(newer, now: now).first?.label == "actors swift")

    let frequent = newer + [search("swift actors", daysAgo: 2)]

    #expect(ReadingRanker.rank(frequent, now: now).first?.label == "swift actors")
}

private func page(
    _ title: String,
    opened: Date,
    dwell: TimeInterval = 60
) -> ReadingPage {
    ReadingPage(
        title: title,
        host: "example.com",
        visits: [ReadingVisit(openedAt: opened, dwell: dwell)]
    )
}

private func minutes(_ count: Double, after date: Date = now) -> Date {
    date.addingTimeInterval(count * 60)
}

@Test func readingRankerAttachesPagesOpenedWithinFiveMinutesAfterASearch() {
    let pages = [
        page("Swift actors guide", opened: minutes(4), dwell: 120),
        page("Swift concurrency", opened: minutes(5), dwell: 60),
        page("Actors in Swift", opened: minutes(6), dwell: 600),
        page("Swift actor isolation", opened: minutes(-1), dwell: 600),
    ]
    let cluster = ReadingRanker.rank([search("swift actors")], pages: pages, now: now).first

    #expect(cluster?.pages.map(\.title) == ["Swift actors guide", "Swift concurrency"])
    #expect(cluster?.dwell == 180)
}

@Test func readingRankerAttachesOnlyPagesThatShareAStemmedWord() {
    let pages = [
        page("Best shoe deals", opened: minutes(1)),
        page("Banana bread recipe", opened: minutes(2)),
        page("The", opened: minutes(3)),
    ]
    let cluster = ReadingRanker.rank([search("running shoes")], pages: pages, now: now).first

    #expect(cluster?.pages.map(\.title) == ["Best shoe deals"])
}

@Test func readingRankerAttachesAtMostThreePagesWithTheLongestDwell() {
    let pages = (1...5).map { index in
        page("swift page \(index)", opened: minutes(1), dwell: Double(index * 10))
    }
    let cluster = ReadingRanker.rank([search("swift actors")], pages: pages, now: now).first

    #expect(cluster?.pages.count == ReadingRanker.pageLimit)
    #expect(cluster?.pages.map(\.title) == ["swift page 5", "swift page 4", "swift page 3"])
    #expect(cluster?.dwell == 120)
}

@Test func readingRankerRanksTopicsWithLongerReadingHigher() {
    let searches = [search("apple pie", daysAgo: 1), search("zebra stripes", daysAgo: 1)]
    let searchedAt = now.addingTimeInterval(-ReadingRanker.secondsPerDay)
    let pages = [page("Why zebras have stripes", opened: minutes(2, after: searchedAt), dwell: 600)]
    let plain = ReadingRanker.rank(searches, now: now)
    let weighted = ReadingRanker.rank(searches, pages: pages, now: now)

    #expect(labels(plain) == ["apple pie", "zebra stripes"])
    #expect(labels(weighted) == ["zebra stripes", "apple pie"])
    let expected = (plain.last?.score ?? 0) * (1 + 0.5 * log(11.0))
    #expect(abs((weighted.first?.score ?? 0) - expected) < 1e-9)
    #expect(ReadingRanker.dwellWeight(0) == 1)
}

@Test func readingRankerAddsNoPagesWhenNothingMatches() {
    let searches = [search("swift actors"), search("kayak paddle", daysAgo: 1)]
    let pages = [
        page("Banana bread recipe", opened: minutes(1)),
        page("Swift actors guide", opened: minutes(30)),
    ]
    let plain = ReadingRanker.rank(searches, now: now)
    let clusters = ReadingRanker.rank(searches, pages: pages, now: now)

    #expect(clusters.allSatisfy { $0.pages.isEmpty && $0.dwell == 0 })
    #expect(clusters.map(\.score) == plain.map(\.score))
}

@Test func readingRankerCountsOnlyTheReadingThatStartsAfterASearch() {
    let longLived = ReadingPage(
        title: "Swift actors guide",
        host: "example.com",
        visits: [
            ReadingVisit(openedAt: minutes(-60), dwell: 3_000),
            ReadingVisit(openedAt: minutes(2), dwell: 90),
            ReadingVisit(openedAt: minutes(20), dwell: 900),
        ]
    )
    let cluster = ReadingRanker.rank([search("swift actors")], pages: [longLived], now: now).first

    #expect(cluster?.pages.map(\.title) == ["Swift actors guide"])
    #expect(cluster?.dwell == 90)
}

@Test func readingRankerCapsTheReadingCreditedToOnePage() {
    let pages = [
        page("Swift actors guide", opened: minutes(1), dwell: 10_000),
        page("Swift actor isolation", opened: minutes(2), dwell: 60),
    ]
    let cluster = ReadingRanker.rank([search("swift actors")], pages: pages, now: now).first

    #expect(cluster?.pages.map(\.title) == ["Swift actors guide", "Swift actor isolation"])
    #expect(cluster?.dwell == ReadingRanker.pageDwellCap + 60)
}
