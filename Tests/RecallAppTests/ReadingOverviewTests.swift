import Foundation
import RecallKit
import Testing

@testable import RecallApp

private let now = Date(timeIntervalSince1970: 1_795_824_000)

private func ago(_ minutes: Double) -> Date {
    now.addingTimeInterval(-minutes * 60)
}

private let clusters = ReadingRanker.rank(
    [
        (query: "swift actors", date: ago(120)),
        (query: "swift actors tutorial", date: ago(30)),
        (query: "kayak paddle", date: ago(600)),
    ],
    pages: [
        ReadingPage(
            title: "Actors | Swift docs",
            host: "docs.swift.org",
            visits: [
                ReadingVisit(openedAt: ago(118), dwell: 240),
                ReadingVisit(openedAt: ago(28), dwell: 60),
            ],
            url: "https://docs.swift.org/actors"
        ),
        ReadingPage(
            title: "Swift tutorial videos",
            host: "swift.example",
            visits: [ReadingVisit(openedAt: ago(29), dwell: 30)],
            url: "javascript:alert(1)"
        ),
    ],
    now: now
)

@Test func readingShowsTopicsWithTheirSearchesAndPages() {
    let overview = ReadingOverview(clusters: clusters)
    #expect(overview.topics.map(\.title) == ["swift actors tutorial", "kayak paddle"])
    let top = overview.topics.first
    #expect(top?.searches == ["swift actors tutorial", "swift actors"])
    #expect(top?.lastSeen == ago(30))
    #expect(top?.pages.map(\.title) == ["Actors | Swift docs", "Swift tutorial videos"])
    #expect(top?.pages.map(\.host) == ["docs.swift.org", "swift.example"])
    let seconds: [TimeInterval] = [300, 30]
    #expect(top?.pages.map(\.seconds) == seconds)
    #expect(top?.pages.first?.link == URL(string: "https://docs.swift.org/actors"))
    #expect(top?.pages.last?.link == nil)
    #expect(overview.topics.last?.pages == [])
}

@Test(arguments: [
    ("https://docs.swift.org/actors", true), ("http://example.com/", true),
    ("HTTPS://EXAMPLE.COM", true), ("file:///etc/hosts", false), ("javascript:alert(1)", false),
    ("mailto:a@example.com", false), ("", false), ("https://", false),
])
func onlyWebPagesOpen(address: String, opens: Bool) {
    #expect((ReadingOverview.link(address) != nil) == opens)
}

@Test func readingNoticeSaysWhatToDo() {
    let empty = ReadingOverview(clusters: [])
    let full = ReadingOverview(clusters: clusters)
    #expect(ReadingOverview.notice(isOpen: false, failed: false, overview: full) == .closed)
    #expect(ReadingOverview.notice(isOpen: true, failed: true, overview: full) == .unreadable)
    #expect(ReadingOverview.notice(isOpen: true, failed: false, overview: empty) == .noSearches)
    #expect(ReadingOverview.notice(isOpen: true, failed: false, overview: nil) == nil)
    #expect(ReadingOverview.notice(isOpen: true, failed: false, overview: full) == nil)
}
