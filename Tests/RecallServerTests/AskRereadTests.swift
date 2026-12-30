import Foundation
import RecallCore
import Testing

@testable import RecallServer
@testable import RecallStorage

private let start = Date(timeIntervalSince1970: 1_798_000_000)

private struct Rereads {
    let folder: URL
    let database: RecallDatabase

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    }

    @discardableResult
    func page(
        at time: Double,
        until end: Double? = nil,
        bundle: String = "example.notes",
        url: String? = nil,
        text: String = "orchard plan"
    ) throws -> Moment {
        let id = UUID()
        try database.moments.insert(
            Moment(
                id: id,
                timestamp: start + time,
                appName: "Notes",
                bundleID: bundle,
                windowTitle: "Plan",
                url: url,
                text: text,
                source: .accessibility,
                updatedAt: end.map { start + $0 }
            )
        )
        return try #require(try saved().first { $0.id == id })
    }

    func saved() throws -> [Moment] {
        try database.moments.recentMoments(from: .distantPast, to: .distantFuture, limit: .max)
    }

    func again(_ moment: Moment, hiding filter: ShareFilter = ShareFilter()) throws -> Moment? {
        let record = try AskTool.current(.screen(moment), in: database.hiding(filter))
        guard case .screen(let found)? = record else { return nil }
        return found
    }

    func steps(_ body: () throws -> Void) throws -> Int {
        var count = 0
        try database.database.whileWanted({ count += 1 }, body)
        return count
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}

private func result(_ moment: Moment) -> SearchResult {
    SearchResult(
        kind: .screen,
        startedAt: moment.timestamp,
        endedAt: moment.updatedAt,
        snippet: moment.text,
        app: moment.appName,
        windowTitle: moment.windowTitle,
        url: moment.url
    )
}

struct AskRereadTests {
    @Test func readingAPageAgainDoesNotWalkThroughTheHistory() throws {
        let day = try Rereads()
        defer { day.remove() }
        try day.database.database.execute(
            """
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000)
            INSERT INTO moments
                (id, timestamp, app_name, bundle_id, window_title, url, text, source, updated_at)
            SELECT printf('%08X-0000-4000-8000-%012X', i, i), 1798000000 - i * 60, 'Notes',
                   'example.notes', 'Plan', NULL, 'page ' || i, 'accessibility',
                   1798000000 - i * 60 + 50
            FROM n
            """
        )
        let last = try day.page(at: 0, until: 30)
        let walk = try day.steps {
            let saved = try day.saved()
            #expect(saved.count == 5_001)
        }
        #expect(walk > 20)
        let checked = try day.steps {
            let again = try day.again(last)
            #expect(again == last)
        }
        #expect(checked <= 3)
        let named = try day.steps {
            let found = try AskTool.exact(result(last), in: day.database)
            #expect(found != nil)
        }
        #expect(named <= 3)
    }

    @Test func everyKindOfPageIsReadAgainAsItself() throws {
        let day = try Rereads()
        defer { day.remove() }
        let pages = [
            try day.page(at: -7_200, until: 3_600),
            try day.page(at: 0),
            try day.page(at: 0, text: "same moment"),
            try day.page(at: 0.0004, until: 0.0004),
            try day.page(at: 0.123_456_7, until: 90.7),
            try day.page(at: 1.0 / 3.0),
        ]
        for page in pages {
            #expect(try day.again(page) == page)
        }
    }

    @Test func theSamePagesAreFoundAsByTheLookupThatReadsEverythingOpenThen() throws {
        let day = try Rereads()
        defer { day.remove() }
        let times: [(Double, Double?)] = [
            (-7_200, 3_600), (0, nil), (0, 0), (0, -0.000_5), (0, 0.000_5), (0.000_4, 0.000_4),
            (0.000_4, 0.000_1), (0.000_9, nil), (0.001, nil), (-0.000_5, 0), (-0.000_5, -0.000_2),
            (0.123_456_7, 90.7), (1.0 / 3.0, nil), (60, 30), (60, 60), (60, 90),
        ]
        for (time, end) in times { try day.page(at: time, until: end) }
        for rule in [ShareFilter(), ShareFilter(bundleIDs: ["example.vault"])] {
            let shared = day.database.hiding(rule)
            for page in try day.saved() {
                let everything = try shared.moments.moments(
                    from: page.timestamp,
                    to: page.timestamp + 0.001
                )
                #expect(try day.again(page, hiding: rule) == everything.first { $0.id == page.id })
                let same = everything.filter {
                    $0.timestamp == page.timestamp && $0.updatedAt == page.updatedAt
                }
                let named = try AskTool.exact(result(page), in: shared)
                #expect((named != nil) == (same.count == 1))
            }
        }
    }

    @Test func aHiddenOrDeletedPageStaysOutAndAChangedOneComesAsItIsNow() throws {
        let day = try Rereads()
        defer { day.remove() }
        let app = try day.page(at: 0, until: 50, bundle: "example.vault")
        let site = try day.page(at: 60, until: 110, url: "https://bank.example/account")
        let gone = try day.page(at: 120, until: 170)
        var changed = try day.page(at: 180, until: 230)
        let kept = try day.page(at: 240, until: 290)

        let hidden = ShareFilter(bundleIDs: ["example.vault"], hosts: ["bank.example"])
        #expect(try day.again(app) == app && day.again(site) == site)
        #expect(try day.again(app, hiding: hidden) == nil)
        #expect(try day.again(site, hiding: hidden) == nil)
        #expect(try day.again(kept, hiding: hidden) == kept)

        try day.database.moments.delete(from: start + 120, to: start + 171)
        #expect(try day.again(gone) == nil)
        try day.page(at: 120, until: 170)
        #expect(try day.again(gone) == nil)

        changed.text = "orchard sold"
        try day.database.moments.update(changed)
        #expect(try day.again(changed)?.text == "orchard sold")
    }

    @Test func aPageFromAHiddenTimeStaysOut() throws {
        let day = try Rereads()
        defer { day.remove() }
        let before = try day.page(at: 0, until: 50, bundle: "example.vault")
        let across = try day.page(at: 60, until: 110, bundle: "example.vault")
        let inside = try day.page(at: 120, until: 130, bundle: "example.vault")
        let other = try day.page(at: 140, until: 150)
        let after = try day.page(at: 200, until: 250, bundle: "example.vault")
        let rule = ShareFilter(intervals: [
            AppHideInterval(bundleID: "example.vault", start: start + 100, end: start + 200)
        ])
        for page in [across, inside] {
            #expect(try day.again(page) == page)
            let found = try AskTool.exact(result(page), in: day.database)
            #expect(found != nil)
            let hidden = try AskTool.exact(result(page), in: day.database.hiding(rule))
            #expect(hidden == nil)
            #expect(try day.again(page, hiding: rule) == nil)
        }
        for page in [before, other, after] {
            let found = try AskTool.exact(result(page), in: day.database.hiding(rule))
            #expect(found != nil)
            #expect(try day.again(page, hiding: rule) == page)
        }
    }

    @Test func anEmptiedPageStaysOut() throws {
        let day = try Rereads()
        defer { day.remove() }
        let page = try day.page(at: 0, until: 50)
        let kept = try day.page(at: 60, until: 110)
        #expect(try day.again(page) == page)
        try day.database.moments.empty(page.id, endingAt: start + 50)
        let emptied = try #require(try day.saved().first { $0.id == page.id })
        #expect(emptied.text.isEmpty && emptied.windowTitle.isEmpty)
        let raw = try AskTool.exact(result(emptied), in: day.database)
        #expect(raw != nil)
        for rule in [ShareFilter(), ShareFilter(bundleIDs: ["example.vault"])] {
            let found = try AskTool.exact(result(emptied), in: day.database.hiding(rule))
            #expect(found == nil)
            #expect(try day.again(page, hiding: rule) == nil)
            #expect(try day.again(emptied, hiding: rule) == nil)
            #expect(try day.again(kept, hiding: rule) == kept)
        }
    }

    @Test func recallsOwnWindowStaysOutOnceAnythingIsHidden() throws {
        let day = try Rereads()
        defer { day.remove() }
        let own = try day.page(at: 0, until: 50, bundle: OwnApp.bundleID)
        let other = try day.page(at: 60, until: 110)
        #expect(try day.again(own) == own)
        let rules = [
            ShareFilter(bundleIDs: ["example.vault"]), ShareFilter(hosts: ["bank.example"]),
            ShareFilter(intervals: [
                AppHideInterval(bundleID: "example.vault", start: start + 900, end: start + 960)
            ]),
        ]
        for rule in rules {
            let found = try AskTool.exact(result(own), in: day.database.hiding(rule))
            #expect(found == nil, "\(rule)")
            #expect(try day.again(own, hiding: rule) == nil, "\(rule)")
            #expect(try day.again(other, hiding: rule) == other, "\(rule)")
        }
    }

    @Test func aPageThatEndsBeforeItStartsStaysOut() throws {
        let day = try Rereads()
        defer { day.remove() }
        let page = try day.page(
            at: 60,
            until: 30,
            bundle: "example.vault",
            url: "https://bank.example/account"
        )
        let rules = [
            ShareFilter(), ShareFilter(bundleIDs: ["example.vault"]),
            ShareFilter(hosts: ["bank.example"]), ShareFilter(hosts: ["other.example"]),
            ShareFilter(intervals: [
                AppHideInterval(bundleID: "example.vault", start: start + 50, end: start + 70)
            ]),
        ]
        for rule in rules {
            let named = try AskTool.exact(result(page), in: day.database.hiding(rule))
            #expect(try day.again(page, hiding: rule) == nil, "\(rule)")
            #expect(named == nil, "\(rule)")
        }
    }
}
