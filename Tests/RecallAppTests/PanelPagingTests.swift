import AppKit
import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallProcessTestSupport
import RecallServer
import RecallStorage
import RecallTestSupport
import SwiftUI
import Testing

@testable import RecallApp

private struct PagingHistory: Sendable {
    let fixture: PanelSearchFixture
    private(set) var rows: [(key: PanelRowKey, item: SearchItem, kind: Int, sequence: Int)] = []

    init(
        screens: Int = 230,
        speech: Int = 95,
        keyword: String = "ledger",
        separator: String = " "
    ) throws {
        fixture = try PanelSearchFixture()
        let apps = ["Browser", "Editor", "Mail", "Calendar", "Notes"]
        let words = [
            "forecast", "shipment", "checkout", "invoice", "warehouse", "training", "release",
            "interview", "inventory", "schedule", "design", "review", "quarter", "support",
            "contract", "roadmap", "metrics", "hiring", "travel", "budget", "vendor", "privacy",
        ]
        var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
        func next() -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33)
        }
        func sentence(_ count: Int) -> String {
            (0..<count).map { _ in words[next() % words.count] }.joined(separator: " ")
        }
        var previous = ""
        var previousTime = 0.0
        for index in 0..<screens {
            var time = Double(index) * 37 + Double(index % 7) * 0.137
            if index % 25 == 24 { time = previousTime }
            var text =
                (0..<(3 + index % 5)).map { line in
                    "Ticket \(index * 10 + line)\(separator)\(sentence(6 + line % 5))"
                }.joined(separator: "\n")
            if index % 3 != 2 { text += "\n\(keyword) entry \(index) \(sentence(4))" }
            if index % 9 == 8 { text = previous }
            let app = apps[index % apps.count]
            let moment = Moment(
                timestamp: fixture.start.addingTimeInterval(time),
                appName: app,
                bundleID: "test.\(app)",
                windowTitle: "Window \(index % 8)",
                text: text,
                source: .accessibility
            )
            try fixture.context.database.moments.insert(moment)
            let item = SearchItem(source: .screen(moment), snippet: "", score: 0, foundBy: [])
            rows.append((item.rowKey, item, 0, index))
            previous = text
            previousTime = time
        }
        for index in 0..<speech {
            var time = Double(index) * 91 + 0.5
            if index % 31 == 30 {
                time = Double(index * 91 / 37) * 37 + Double(index * 91 / 37 % 7) * 0.137
            }
            let text: String
            switch index % 7 {
            case 3: text = "Let's move on to the next agenda item"
            case 5: text = "Okay"
            case 6 where index % 2 == 0: text = ""
            default: text = "\(index % 2 == 0 ? keyword : "notes") call \(index) \(sentence(7))"
            }
            let record = try fixture.context.database.transcripts.insert(
                TranscriptRecord(
                    stream: index % 4 == 0 ? .mic : .system,
                    startedAt: fixture.start.addingTimeInterval(time),
                    endedAt: fixture.start.addingTimeInterval(time + 6),
                    speaker: index % 4 == 0 ? nil : "Speaker \(index % 3 + 1)",
                    text: text
                )
            )
            guard !text.isEmpty else { continue }
            let item = SearchItem(source: .audio(record), snippet: "", score: 0, foundBy: [])
            rows.append((item.rowKey, item, 1, index))
        }
    }

    func clean() { fixture.clean() }

    var newestFirst: [SearchItem] {
        rows.sorted { left, right in
            let leftTime = left.item.time.timeIntervalSince1970
            let rightTime = right.item.time.timeIntervalSince1970
            if leftTime != rightTime { return leftTime > rightTime }
            if left.kind != right.kind { return left.kind < right.kind }
            return left.sequence > right.sequence
        }.map(\.item)
    }
}

private func grouped(
    _ items: [SearchItem],
    window: Int = 120
) -> [(key: PanelRowKey, similar: Int)] {
    var result: [(key: PanelRowKey, similar: Int)] = []
    var screens: [(ordinal: Int, hash: UInt64, index: Int)] = []
    var speech: [(ordinal: Int, text: String, index: Int)] = []
    var screenCount = 0
    var speechCount = 0
    for item in items {
        switch item.source {
        case .screen(let moment):
            screenCount += 1
            guard let hash = SimHash.of(moment.text) else { break }
            if let match = screens.first(where: {
                screenCount - $0.ordinal < window
                    && SimHash.distance($0.hash, hash) <= Diversify.nearDistance
            }) {
                result[match.index].similar += item.similar + 1
                continue
            }
            screens.append((screenCount, hash, result.count))
        case .audio(let record):
            speechCount += 1
            let words = record.text.split(whereSeparator: \.isWhitespace)
            guard words.count >= 4 else { break }
            let text =
                "\(record.stream.rawValue)|\(record.speaker ?? "")|"
                + words.joined(separator: " ").lowercased()
            if let match = speech.first(where: {
                speechCount - $0.ordinal < window && $0.text == text
            }) {
                result[match.index].similar += item.similar + 1
                continue
            }
            speech.append((speechCount, text, result.count))
        }
        result.append((item.rowKey, item.similar))
    }
    return result
}

private struct Scrolled {
    var items: [SearchItem]
    var pages: [Int]
}

private func scroll(
    _ search: PanelSearch,
    _ request: RecallKit.SearchRequest
) async throws -> Scrolled {
    var page = try await search.page(request)
    var items = page.items
    var pages = [page.items.count]
    while let next = page.next {
        page = try await search.page(after: next)
        for (key, added) in page.similar {
            let index = try #require(items.firstIndex { $0.rowKey == key })
            items[index].similar += added
        }
        items += page.items
        pages.append(page.items.count)
        try #require(pages.count < 100)
    }
    return Scrolled(items: items, pages: pages)
}

@Test func quickSearchKeepsMeaningfulSymbolsOnEveryPage() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let changes = [
        "Net impact +500 credits", "Net impact -500 credits",
        "Deploy when tests == 0", "Deploy when tests != 0",
        "Cost 5.75 each", "Cost 5,75 each",
        "Publish ✅ now", "Publish ❌ now",
    ]
    let expected = Set(changes.indices.map { fixture.start.addingTimeInterval(Double($0 * 8)) })
    for (index, change) in changes.enumerated() {
        try fixture.screen(Double(index * 8), text: "Balance \(change)")
    }
    try fixture.screen(70, text: "Balance failed: 3 errors in Module.swift")
    try fixture.screen(
        75,
        app: "Editor",
        text: "  balance\tFAILED   3\nerrors in module\u{A0}swift. "
    )
    for width in [1, 2, 3, 4, 7, 30] {
        let result = try await scroll(
            fixture.search,
            .init(query: "balance", mode: .keyword, limit: width)
        )
        let distinct = result.items.filter { $0.similar == 0 }
        #expect(Set(distinct.map(\.time)) == expected)
        #expect(result.items.count == changes.count + 1)
        #expect(result.items.map(\.similar).reduce(0, +) == 1)
    }
}

@Test(arguments: [false, true])
func quickSearchKeepsLaterVisitsWhenAnUnrelatedMatchAppearsAtDepth(web: Bool) async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    func add(_ offset: Double, _ text: String) throws {
        try fixture.context.database.moments.insert(
            Moment(
                timestamp: fixture.start.addingTimeInterval(offset),
                appName: "Editor",
                bundleID: "test.editor",
                windowTitle: "Review",
                url: web ? "https://workshop.example/review" : nil,
                text: text,
                source: .accessibility
            )
        )
    }
    try add(1, "Balance review")
    try add(1_081, "Balance review")
    try add(541, "Balance " + String(repeating: "detail separate planning context ", count: 100))
    for index in 2...10 {
        try fixture.screen(2_000 + Double(index), text: "Balance other draft record \(index)")
    }
    var order: [PanelRowKey]?
    for width in [1, 2, 3, 4, 7, 30] {
        let result = try await scroll(
            fixture.search,
            .init(query: "balance", mode: .keyword, limit: width)
        )
        let keys = result.items.map(\.rowKey)
        #expect(Set(keys).count == 12)
        #expect(keys.count == 12)
        #expect(result.items.allSatisfy { $0.similar == 0 })
        if let order { #expect(keys == order) }
        order = keys
    }
}

@Test(.timeLimit(.minutes(2))) func panelLatestMomentsPageThroughTheWholeHistoryInOrder()
    async throws
{
    let history = try PagingHistory()
    defer { history.clean() }
    let request = RecallKit.SearchRequest(query: "", limit: 40)

    let scrolled = try await scroll(history.fixture.search, request)

    let expected = grouped(history.newestFirst)
    #expect(scrolled.items.map(\.rowKey) == expected.map(\.key))
    #expect(scrolled.items.map(\.similar) == expected.map(\.similar))
    #expect(Set(scrolled.items.map(\.rowKey)).count == scrolled.items.count)
    #expect(scrolled.items.count > 100)
    #expect(scrolled.pages.count >= 5)
    #expect(scrolled.pages.dropLast().allSatisfy { $0 == 40 })
    let first = try await history.fixture.search.results(request)
    #expect(first.items.map(\.rowKey) == Array(expected.prefix(40)).map(\.key))
}

@Test(
    .timeLimit(.minutes(2)),
    arguments: [
        RecallKit.SearchRequest(query: "", kind: .screen, limit: 40),
        RecallKit.SearchRequest(query: "", kind: .audio, limit: 40),
        RecallKit.SearchRequest(query: "", app: "mail", limit: 40),
        RecallKit.SearchRequest(query: "", speaker: "speaker 2", limit: 40),
        RecallKit.SearchRequest(
            query: "",
            since: Date(timeIntervalSince1970: 1_700_000_000 + 1_000),
            until: Date(timeIntervalSince1970: 1_700_000_000 + 6_000),
            limit: 40
        ),
    ]
)
func panelLatestMomentsKeepFiltersOnEveryPage(_ request: RecallKit.SearchRequest) async throws {
    let history = try PagingHistory()
    defer { history.clean() }

    let scrolled = try await scroll(history.fixture.search, request)

    let kept = history.newestFirst.filter { item in
        let time = item.time
        if let since = request.since, time < since { return false }
        if let until = request.until, time >= until { return false }
        switch item.source {
        case .screen(let moment):
            guard request.kind != .audio, request.speaker == nil else { return false }
            return request.app.map { moment.appName.caseInsensitiveCompare($0) == .orderedSame }
                ?? true
        case .audio(let record):
            guard request.kind != .screen, request.app == nil else { return false }
            return request.speaker.map {
                record.speaker?.caseInsensitiveCompare($0) == .orderedSame
            } ?? true
        }
    }
    let expected = grouped(kept)
    #expect(!expected.isEmpty)
    #expect(scrolled.items.map(\.rowKey) == expected.map(\.key))
    #expect(scrolled.items.map(\.similar) == expected.map(\.similar))
}

@Test(.timeLimit(.minutes(2)), arguments: [" ", " • "])
func panelKeywordMatchesPageInTheSameOrderAsOneDeepSearch(separator: String) async throws {
    let history = try PagingHistory(separator: separator)
    defer { history.clean() }
    var request = RecallKit.SearchRequest(query: "ledger", mode: .keyword, limit: 40)
    request.askedAt = history.fixture.start.addingTimeInterval(86_400)
    request.newerFirst = NewerFirst.forPeople

    let scrolled = try await scroll(history.fixture.search, request)

    var deep = request
    deep.limit = 10_000
    deep.matchLastWordPrefix = true
    let oracle = try await SearchService(database: history.fixture.context.database, engine: nil)
        .search(deep)
    #expect(scrolled.items.map(\.rowKey) == oracle.items.map(\.rowKey))
    #expect(scrolled.items.map(\.similar) == oracle.items.map(\.similar))
    #expect(scrolled.items.count > 100)
    #expect(scrolled.pages.count >= 4)
    var first = request
    first.matchLastWordPrefix = true
    let single = try await SearchService(database: history.fixture.context.database, engine: nil)
        .search(first)
    #expect(
        scrolled.items.prefix(scrolled.pages[0]).map(\.rowKey) == single.items.map(\.rowKey)
    )
    let matching = history.rows.filter {
        switch $0.item.source {
        case .screen(let moment): moment.text.contains("ledger")
        case .audio(let record): record.text.contains("ledger")
        }
    }
    let shown = Set(scrolled.items.map(\.rowKey))
    let folded = scrolled.items.map(\.similar).reduce(0, +)
    #expect(folded > 0)
    #expect(shown.count + folded == matching.count)
    #expect(shown.isSubset(of: Set(matching.map(\.key))))
}

@Test func pagesFromMinutesToWeeksAgoNeverRepeatOrDropAMatch() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let weeks = 21.0 * 86_400
    for number in 0..<170 {
        let left = Double(170 - number) / 170
        try fixture.screen(
            weeks * (1 - left * left * left) - 60,
            app: "App \(number)",
            text: String(repeating: "ledger ", count: 1 + number % 7) + "row \(number)"
        )
    }
    var request = RecallKit.SearchRequest(query: "ledger", limit: 40)
    request.askedAt = fixture.start.addingTimeInterval(weeks)

    let scrolled = try await scroll(fixture.search, request)

    let keys = scrolled.items.map(\.rowKey)
    #expect(Set(keys).count == keys.count)
    #expect(keys.count + scrolled.items.map(\.similar).reduce(0, +) == 170)
}

@Test(.timeLimit(.minutes(2))) func panelHybridPagesNeverRepeatOrDropAMatch() async throws {
    let history = try PagingHistory(screens: 150, speech: 60)
    defer { history.clean() }
    let engine = HashingEmbeddingEngine(modelID: EmbeddingModel.bgeSmallEnglish.id)
    let now = history.fixture.start.addingTimeInterval(86_400 * 30)
    try await EmbeddingIndexer(
        database: history.fixture.context.database,
        engine: engine,
        battery: .never
    ).indexAll(now: { now })
    let search = PanelSearch(
        context: history.fixture.context,
        search: ServiceSearch(database: history.fixture.context.database, engine: engine)
    )

    let scrolled = try await scroll(search, .init(query: "ledger forecast", limit: 40))

    let keys = scrolled.items.map(\.rowKey)
    #expect(Set(keys).count == keys.count)
    #expect(scrolled.pages.count >= 4)
    #expect(scrolled.pages.dropLast().allSatisfy { $0 == 40 })
    let first = try await search.results(.init(query: "ledger forecast", limit: 40))
    #expect(Array(keys.prefix(first.items.count)) == first.items.map(\.rowKey))
    var deep = RecallKit.SearchRequest(query: "ledger forecast", limit: 10_000)
    deep.matchLastWordPrefix = true
    let oracle = try await SearchService(database: history.fixture.context.database, engine: engine)
        .search(deep)
    #expect(oracle.items.count > 100)
    let missing = oracle.items.filter { !covered($0, by: scrolled.items) }
    #expect(missing.isEmpty)
    #expect(Set(keys).isSubset(of: Set(history.rows.map(\.key))))
}

private func covered(_ item: SearchItem, by shown: [SearchItem]) -> Bool {
    shown.contains { row in
        if row.rowKey == item.rowKey { return true }
        switch (row.source, item.source) {
        case (.screen(let left), .screen(let right)):
            guard let a = SimHash.of(left.text), let b = SimHash.of(right.text) else {
                return false
            }
            return SimHash.distance(a, b) <= Diversify.nearDistance
        case (.audio(let left), .audio(let right)):
            let words = right.text.split(whereSeparator: \.isWhitespace)
            return words.count >= 4 && left.stream == right.stream && left.speaker == right.speaker
                && left.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    .lowercased()
                    == words.joined(separator: " ").lowercased()
        default:
            return false
        }
    }
}

@Test(.timeLimit(.minutes(2))) func panelLaterPagesIgnoreNewerRowsAndSkipDeletedOnes() async throws
{
    let history = try PagingHistory(screens: 120, speech: 0)
    defer { history.clean() }
    let database = history.fixture.context.database
    let first = try await history.fixture.search.page(.init(query: "", limit: 40))
    let cursor = try #require(first.next)
    let last = try #require(first.items.last?.time)
    try history.fixture.screen(1_000_000, text: "Brand new moment recorded after the panel opened")
    let gone = history.newestFirst.filter { $0.time < last }.prefix(5)
    let cut = try #require(gone.last?.time)
    try database.moments.delete(from: cut, to: last)

    let second = try await history.fixture.search.page(after: cursor)

    let shown = Set(first.items.map(\.rowKey))
    #expect(second.items.allSatisfy { !shown.contains($0.rowKey) })
    #expect(second.items.allSatisfy { $0.time < cut || $0.time == last })
    #expect(!second.items.contains { $0.snippet.contains("Brand new") })
    #expect(second.items.count == 40)
}

@Test(.timeLimit(.minutes(2))) func panelTypedPagesDropRowsDeletedAfterTheRankingWasRead()
    async throws
{
    let history = try PagingHistory(screens: 230, speech: 300)
    defer { history.clean() }
    let search = history.fixture.search
    var page = try await search.page(.init(query: "ledger", mode: .keyword, limit: 40))
    var shown = page.items.map(\.rowKey)
    for _ in 0..<2 {
        page = try await search.page(after: try #require(page.next))
        shown += page.items.map(\.rowKey)
    }
    #expect(shown.count == 120)
    func waiting(_ screen: Bool) -> Set<PanelRowKey> {
        Set(
            history.rows.filter { row in
                switch row.item.source {
                case .screen(let moment): screen && moment.text.contains("ledger")
                case .audio(let record): !screen && record.text.contains("ledger")
                }
            }.map(\.key)
        ).subtracting(shown)
    }
    #expect(waiting(false).count > 5)
    #expect(waiting(true).count > 20)
    try history.fixture.context.database.transcripts.delete(from: .distantPast, to: .distantFuture)

    var later: [SearchItem] = []
    while let next = page.next {
        page = try await search.page(after: next)
        later += page.items
    }

    #expect(!later.isEmpty)
    #expect(Set(later.map(\.rowKey)).isSubset(of: waiting(true)))
    #expect(Set(shown + later.map(\.rowKey)).count == shown.count + later.count)
}

@Test(.timeLimit(.minutes(10))) func panelPageCancellationStopsARunningQuery() async throws {
    let history = try PagingHistory(screens: 150, speech: 40)
    defer { history.clean() }
    let slow = Switch()
    let log = SlowLog()
    let engine = SlowEngine(slow: slow, log: log)
    let now = history.fixture.start.addingTimeInterval(86_400 * 30)
    try await EmbeddingIndexer(
        database: history.fixture.context.database,
        engine: engine,
        battery: .never
    ).indexAll(now: { now })
    let search = PanelSearch(
        context: history.fixture.context,
        search: ServiceSearch(database: history.fixture.context.database, engine: engine)
    )
    let first = try await search.page(.init(query: "ledger", limit: 40))
    let cursor = try #require(first.next)
    slow.on = true
    let task = Task { try await search.page(after: cursor) }
    try await waitUntil("the query to run") { log.hasBegun }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    try await waitUntil("the query to stop") { log.wasCutShort }
}

@Test(.timeLimit(.minutes(2))) func panelFirstLatestPageMatchesTheSingleShotList() async throws {
    let history = try PagingHistory()
    defer { history.clean() }
    let all = history.newestFirst
    let screens = Set(
        all.filter { if case .screen = $0.source { true } else { false } }
            .prefix(120).map(\.rowKey)
    )
    let speech = Set(
        all.filter { if case .audio = $0.source { true } else { false } }
            .prefix(120).map(\.rowKey)
    )
    let candidates = all.filter { screens.contains($0.rowKey) || speech.contains($0.rowKey) }
    var first: [String: Int] = [:]
    var single: [PanelRowKey] = []
    for item in Diversify.apply(candidates) {
        if case .audio(let record) = item.source {
            let words = record.text.split(whereSeparator: \.isWhitespace)
            if words.count >= 4 {
                let key =
                    "\(record.stream.rawValue)|\(record.speaker ?? "")|"
                    + words.joined(separator: " ").lowercased()
                if first[key] != nil { continue }
                first[key] = single.count
            }
        }
        single.append(item.rowKey)
    }

    let page = try await history.fixture.search.page(.init(query: "", limit: 40))

    #expect(page.items.map(\.rowKey) == Array(single.prefix(40)))
}

@MainActor @Test(.timeLimit(.minutes(2))) func aLetterTypedAndDeletedStillLoadsMore() async throws {
    let history = try await offMain { try PagingHistory() }
    defer { history.clean() }
    let model = SearchPanelModel()
    await model.refresh(model.request, using: history.fixture.search)
    #expect(model.showsMore)
    model.reachedRow(35)
    #expect(model.pageDemand != nil)

    model.request.query = "l"
    #expect(model.pageDemand == nil)
    #expect(!model.showsMore)
    model.request.query = ""

    #expect(model.showsMore)
    #expect(model.pageDemand != nil)
}

@MainActor @Test(.timeLimit(.minutes(2))) func panelLoadsMoreOnlyNearTheEndAndKeepsRowsInPlace()
    async throws
{
    let history = try await offMain { try PagingHistory() }
    defer { history.clean() }
    let search = history.fixture.search
    let model = SearchPanelModel()
    await model.refresh(model.request, using: search)
    let first = model.items
    #expect(first.count == 40)
    #expect(model.hasMore)
    model.reachedRow(10)
    #expect(model.pageDemand == nil)
    model.selection = 7
    model.reachedRow(25)
    #expect(model.pageDemand != nil)
    await model.loadMore(using: search)
    #expect(model.items.count == 80)
    #expect(model.items.prefix(40).map(\.rowKey) == first.map(\.rowKey))
    #expect(model.selection == 7)
    #expect(model.pageDemand == nil)
    #expect(!model.loadingMore)

    model.reachedRow(150)
    try await drain(model, using: search)
    #expect(model.items.count == 200)
    #expect(model.hasMore)
    model.reachedRow(model.items.count)
    try await drain(model, using: search)
    while model.hasMore {
        model.reachedRow(model.items.count)
        try #require(model.pageDemand != nil)
        await model.loadMore(using: search)
    }
    let all = try await offMain { grouped(history.newestFirst) }
    #expect(model.items.map(\.rowKey) == all.map(\.key))
    #expect(model.items.map(\.similar) == all.map(\.similar))
    model.reachedRow(model.items.count)
    #expect(model.pageDemand == nil)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func panelKeyboardSelectionLoadsAheadWhileAPageIsInFlight() async throws {
    let history = try await offMain { try PagingHistory() }
    defer { history.clean() }
    let gate = PageGate()
    let search = try await gatedSearch(history, gate: gate)
    let model = SearchPanelModel()
    model.request.query = "ledger"
    await model.refresh(model.request, using: search)
    #expect(model.items.count == 40)
    for _ in 0..<25 { model.move(1) }
    #expect(model.pageDemand != nil)
    let load = try await gate.hold { await model.loadMore(using: search) }
    try #require(model.loadingMore)
    for _ in 0..<30 { model.move(1) }
    #expect(model.selection == 39)
    #expect(model.loadingMore)
    gate.open()
    await load.value
    #expect(model.items.count == 80)
    #expect(model.selection == 39)
    #expect(model.pageDemand == nil)
    for _ in 0..<30 { model.move(1) }
    #expect(model.selection == 69)
    #expect(model.pageDemand != nil)
}

@MainActor @Test(.timeLimit(.minutes(2))) func panelDropsAPageWhenTheSearchChangesOrAccessEnds()
    async throws
{
    let history = try await offMain { try PagingHistory() }
    defer { history.clean() }
    let gate = PageGate()
    let search = try await gatedSearch(history, gate: gate)
    let model = SearchPanelModel()
    model.request.query = "ledger"
    await model.refresh(model.request, using: search)
    model.reachedRow(39)
    let load = try await gate.hold { await model.loadMore(using: search) }
    try #require(model.loadingMore)
    model.request.kind = .screen
    gate.open()
    await load.value
    #expect(model.items.count == 40)
    #expect(model.loading)
    #expect(!model.loadingMore)
    #expect(model.pageDemand == nil)
    model.reachedRow(39)
    #expect(model.pageDemand == nil)
    model.request.kind = .all
    #expect(!model.loading)
    model.reachedRow(39)
    #expect(model.pageDemand != nil)
    await model.loadMore(using: search)
    #expect(model.items.count == 80)
    model.request.kind = .screen

    await model.refresh(model.request, using: search)
    let screens = model.items
    #expect(screens.allSatisfy { if case .screen = $0.source { true } else { false } })
    model.reachedRow(39)
    await model.loadMore(using: search) { false }
    #expect(model.items == screens)
    #expect(model.pageDemand == nil)
    #expect(model.hasMore)
    #expect(!model.loadingMore)
    model.retryPage()
    #expect(model.pageDemand != nil)
    await model.loadMore(using: search) { false }
    model.reachedRow(39)
    let ended = Switch()
    await model.loadMore(using: search) {
        defer { ended.on = true }
        return !ended.on
    }
    #expect(model.items == screens)
    #expect(!model.loadingMore)
}

private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var on: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

private final class SlowLog: @unchecked Sendable {
    private let lock = NSLock()
    private var began = false
    private var ended = false
    var hasBegun: Bool { lock.withLock { began } }
    var wasCutShort: Bool { lock.withLock { ended } }
    func begin() { lock.withLock { began = true } }
    func cutShort() { lock.withLock { ended = true } }
}

private struct FlakyEngine: EmbeddingEngine {
    let base = HashingEmbeddingEngine(modelID: EmbeddingModel.bgeSmallEnglish.id)
    let failing: Switch
    var modelID: String { base.modelID }
    var dimensions: Int { base.dimensions }
    var maxCharacters: Int { base.maxCharacters }
    func prepare() async throws {}
    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        if failing.on { throw CocoaError(.fileReadUnknown) }
        return try await base.embed(texts, as: purpose)
    }
}

private struct SlowEngine: EmbeddingEngine {
    let base = HashingEmbeddingEngine(modelID: EmbeddingModel.bgeSmallEnglish.id)
    let slow: Switch
    let log: SlowLog
    var modelID: String { base.modelID }
    var dimensions: Int { base.dimensions }
    var maxCharacters: Int { base.maxCharacters }
    func prepare() async throws {}
    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        if slow.on {
            log.begin()
            do {
                try await Task.sleep(for: .seconds(longestWait))
            } catch {
                log.cutShort()
                throw error
            }
        }
        return try await base.embed(texts, as: purpose)
    }
}

private final class PageGate: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var parked: [CheckedContinuation<Void, Never>] = []
    private let arrivals: AsyncStream<Void>
    private let arrival: AsyncStream<Void>.Continuation

    init() {
        (arrivals, arrival) = AsyncStream.makeStream()
    }

    @MainActor
    func hold(_ work: @escaping @MainActor () async -> Void) async throws -> Task<Void, Never> {
        lock.withLock { held = true }
        let task = Task {
            await work()
            arrival.finish()
        }
        var reached = arrivals.makeAsyncIterator()
        guard await reached.next() != nil else {
            open()
            throw PageGateError.pageNeverStarted
        }
        return task
    }

    func pass() async {
        await withCheckedContinuation { continuation in
            let waits = lock.withLock {
                guard held else { return false }
                parked.append(continuation)
                return true
            }
            if waits { arrival.yield() } else { continuation.resume() }
        }
    }

    func open() {
        let waiting = lock.withLock {
            held = false
            defer { parked = [] }
            return parked
        }
        for continuation in waiting { continuation.resume() }
    }
}

private enum PageGateError: Error {
    case pageNeverStarted
}

private struct GatedEngine: EmbeddingEngine {
    let base = HashingEmbeddingEngine(modelID: EmbeddingModel.bgeSmallEnglish.id)
    let gate: PageGate
    var modelID: String { base.modelID }
    var dimensions: Int { base.dimensions }
    var maxCharacters: Int { base.maxCharacters }
    func prepare() async throws {}
    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        await gate.pass()
        return try await base.embed(texts, as: purpose)
    }
}

private func gatedSearch(_ history: PagingHistory, gate: PageGate) async throws -> PanelSearch {
    let engine = GatedEngine(gate: gate)
    let now = history.fixture.start.addingTimeInterval(86_400 * 30)
    try await EmbeddingIndexer(
        database: history.fixture.context.database,
        engine: engine,
        battery: .never
    ).indexAll(now: { now })
    return PanelSearch(
        context: history.fixture.context,
        search: ServiceSearch(database: history.fixture.context.database, engine: engine)
    )
}

@MainActor @Test(.timeLimit(.minutes(2))) func panelRetriesAPageAfterATransientFailure()
    async throws
{
    let history = try await offMain { try PagingHistory(screens: 150, speech: 40) }
    defer { history.clean() }
    let failing = Switch()
    let engine = FlakyEngine(failing: failing)
    let now = history.fixture.start.addingTimeInterval(86_400 * 30)
    try await EmbeddingIndexer(
        database: history.fixture.context.database,
        engine: engine,
        battery: .never
    ).indexAll(now: { now })
    let search = PanelSearch(
        context: history.fixture.context,
        search: ServiceSearch(database: history.fixture.context.database, engine: engine)
    )
    let model = SearchPanelModel()
    model.request.query = "ledger"
    await model.refresh(model.request, using: search)
    let first = model.items
    #expect(first.count == 40)
    failing.on = true
    model.reachedRow(39)
    await model.loadMore(using: search)
    #expect(model.items == first)
    #expect(model.pageError != nil)
    #expect(model.hasMore)
    #expect(model.pageDemand == nil)
    failing.on = false
    model.reachedRow(39)
    model.move(1)
    #expect(model.pageDemand == nil)
    #expect(model.pageError != nil)
    model.retryPage()
    #expect(model.pageError == nil)
    #expect(model.pageDemand != nil)
    await model.loadMore(using: search)
    #expect(model.items.count == 80)
    #expect(model.items.prefix(40).map(\.rowKey) == first.map(\.rowKey))
    #expect(Set(model.items.map(\.rowKey)).count == 80)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func panelClosingWhileAPageLoadsLeavesRowsAndAllowsALaterLoad() async throws {
    let history = try await offMain { try PagingHistory() }
    defer { history.clean() }
    let gate = PageGate()
    let search = try await gatedSearch(history, gate: gate)
    let model = SearchPanelModel()
    model.request.query = "ledger"
    await model.refresh(model.request, using: search)
    let first = model.items
    model.reachedRow(39)
    let load = try await gate.hold { await model.loadMore(using: search) }
    try #require(model.loadingMore)
    load.cancel()
    gate.open()
    await load.value
    #expect(model.items == first)
    #expect(!model.loadingMore)
    #expect(model.pageDemand == nil)
    #expect(model.pageError == nil)
    #expect(model.hasMore)
    model.reachedRow(39)
    await model.loadMore(using: search)
    #expect(model.items.count == 80)
}

@Test(.timeLimit(.minutes(2)))
func panelTiesOnAPageBoundaryKeepScreenBeforeSpeechAndNewerRowsFirst() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let texts = ["Alpha budget notes", "Bravo shipping list", "Charlie hiring plan", "Delta"]
    for (index, text) in texts.enumerated() {
        try fixture.screen(index < 2 ? 10.5 : 9.25, app: "App\(index)", text: text)
        try fixture.context.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: fixture.start.addingTimeInterval(index < 2 ? 10.5 : 9.25),
                endedAt: fixture.start.addingTimeInterval(12),
                speaker: nil,
                text: "Spoken line number \(index) about \(text)"
            )
        )
    }

    let scrolled = try await scroll(fixture.search, .init(query: "", limit: 1))

    let names = scrolled.items.map { item -> String in
        switch item.source {
        case .screen(let moment): moment.appName
        case .audio(let record): "speech \(record.id ?? -1)"
        }
    }
    #expect(
        names == [
            "App1", "App0", "speech 2", "speech 1", "App3", "App2", "speech 4", "speech 3",
        ]
    )
    #expect(scrolled.pages == Array(repeating: 1, count: 8))
}

@Test(.timeLimit(.minutes(2))) func panelTypedPagesReachDistinctMatchesBehindARunOfDuplicates()
    async throws
{
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<150 {
        try fixture.screen(Double(1_000 + index), app: "Dashboard", text: "ledger dashboard")
    }
    let words = [
        "forecast", "shipment", "checkout", "invoice", "warehouse", "training", "release",
        "interview", "inventory", "schedule", "design", "review", "quarter", "support",
    ]
    for index in 0..<30 {
        let text = (0..<12).map { words[($0 * 7 + index * 5 + $0 * index) % words.count] }
        try fixture.screen(
            Double(index),
            app: "Editor",
            text: "Report \(index) ledger " + text.joined(separator: " ") + " page \(index * 31)"
        )
    }
    let request = RecallKit.SearchRequest(query: "ledger", mode: .keyword, limit: 40)

    let single = try await fixture.search.results(request)
    let scrolled = try await scroll(fixture.search, request)

    #expect(single.items.count < 40)
    let reports = scrolled.items.filter {
        if case .screen(let moment) = $0.source {
            return moment.appName == "Editor"
        } else {
            return false
        }
    }
    let shown = Set(reports.map(\.rowKey))
    var deep = request
    deep.limit = 10_000
    deep.matchLastWordPrefix = true
    let oracle = try await SearchService(database: fixture.context.database, engine: nil)
        .search(deep)
    let expected = oracle.items.filter {
        if case .screen(let moment) = $0.source {
            return moment.appName == "Editor"
        } else {
            return false
        }
    }
    #expect(expected.count > 10)
    #expect(Set(expected.map(\.rowKey)) == shown)
    #expect(scrolled.items.count == oracle.items.count)
}

@Test(.timeLimit(.minutes(2))) func panelFoldsRepeatedScreensOnlyWithinTheCandidateWindow()
    async throws
{
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let dashboard = "Daily dashboard with open tickets, build status and the on call rota"
    try fixture.screen(0, app: "Dashboard", text: dashboard)
    let words = ["forecast", "shipment", "checkout", "invoice", "warehouse", "training"]
    for index in 1...130 {
        let text = (0..<10).map { words[($0 * index + index / 3 + $0) % words.count] }
        try fixture.screen(
            Double(index),
            app: "Editor",
            text: "Draft \(index) " + text.joined(separator: " ") + " revision \(index * 17)"
        )
    }
    try fixture.screen(131, app: "Dashboard", text: dashboard)
    try fixture.screen(132, app: "Dashboard", text: dashboard)

    let scrolled = try await scroll(fixture.search, .init(query: "", limit: 40))

    let dashboards = scrolled.items.filter {
        if case .screen(let moment) = $0.source {
            return moment.appName == "Dashboard"
        } else {
            return false
        }
    }
    #expect(dashboards.map(\.similar) == [1, 0])
    #expect(dashboards.map(\.time) == [132, 0].map { fixture.start.addingTimeInterval($0) })
}

@MainActor
@Test(
    .enabled(if: ProcessInfo.processInfo.environment["RECALL_PANEL_UI_TEST"] == "1"),
    .timeLimit(.minutes(10))
)
func panelHostedListLoadsOlderPagesAsRowsAppear() async throws {
    let history = try await offMain { try PagingHistory() }
    defer { history.clean() }
    var state = MenuState()
    state.isDatabaseOpen = true
    let model = SearchPanelModel()
    model.update(state, search: history.fixture.search)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 720, height: 490),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    let host = NSHostingView(
        rootView: SearchPanelView(
            model: model,
            marks: model.marks,
            canAccess: { _ in true },
            dismiss: {}
        )
    )
    window.contentView = host
    defer {
        window.contentView = nil
        window.close()
    }
    try await settle(host) { model.items.count == 40 && !model.loading }
    for _ in 0..<40 {
        spin(host)
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(model.items.count == 40)
    #expect(model.pageDemand == nil)
    var counts: [Int] = []
    while model.hasMore {
        let before = model.items
        model.selection = before.count - 1
        try await settle(host) { model.items.count > before.count || !model.hasMore }
        try await settle(host) { !model.loadingMore }
        #expect(model.items.prefix(before.count).map(\.rowKey) == before.map(\.rowKey))
        #expect(model.selection == before.count - 1)
        counts.append(model.items.count)
        try #require(counts.count < 40)
    }
    let all = try await offMain { grouped(history.newestFirst) }
    #expect(model.items.map(\.rowKey) == all.map(\.key))
    #expect(model.items.map(\.similar) == all.map(\.similar))
    #expect(counts.count >= 5)
    #expect(counts.contains { $0 > 100 })
    model.request.kind = .screen
    try await settle(host) { !model.loading && !model.loadingMore }
    for _ in 0..<40 {
        spin(host)
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(model.items.count == 40)
    #expect(model.pageDemand == nil)
    #expect(!model.loadingMore)
    window.contentView = nil
    window.close()
    let closed = model.items
    model.reachedRow(model.items.count)
    #expect(model.pageDemand != nil)
    for _ in 0..<40 {
        spin(host)
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(!model.loadingMore)
    #expect(model.items == closed)
}

@MainActor
private func settle(
    _ host: NSView,
    line: UInt = #line,
    until done: () -> Bool
) async throws {
    try await waitUntil("the hosted panel to settle", line: line) {
        spin(host)
        try await Task.sleep(for: .milliseconds(5))
        return done()
    }
}

@MainActor
private func spin(_ host: NSView) {
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.005))
}

@MainActor
private func drain(_ model: SearchPanelModel, using search: PanelSearch) async throws {
    for _ in 0..<50 where model.pageDemand != nil { await model.loadMore(using: search) }
    try #require(model.pageDemand == nil)
}

private func offMain<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
) async throws -> Value {
    try await Task.detached(operation: work).value
}
