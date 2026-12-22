import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallServer
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallApp

private actor DeletingEngine: EmbeddingEngine {
    private let base = HashingEmbeddingEngine()
    private let call: Int
    private let remove: @Sendable () throws -> Void
    private(set) var calls = 0
    nonisolated let modelID = HashingEmbeddingEngine().modelID
    nonisolated let dimensions = HashingEmbeddingEngine().dimensions
    nonisolated let maxCharacters = HashingEmbeddingEngine().maxCharacters

    init(onCall call: Int, remove: @escaping @Sendable () throws -> Void) {
        self.call = call
        self.remove = remove
    }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        calls += 1
        if calls == call { try remove() }
        return try await base.embed(texts, as: purpose)
    }
}

private func texts(_ items: [SearchItem]) -> [String] {
    items.map { item in
        switch item.source {
        case .screen(let moment): moment.text
        case .audio(let record): record.text
        }
    }
}

@Test(arguments: [1, 2]) func panelLeavesOutRowsDeletedDuringAnyModelWait(call: Int) async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0, text: "Project planning cedar")
    try fixture.audio(0)
    try fixture.screen(600, text: "Project planning garden")
    let database = fixture.context.database
    let start = fixture.start
    let engine = DeletingEngine(onCall: call) {
        _ = try database.deleteRecords(from: start, to: start.addingTimeInterval(10))
    }
    let search = PanelSearch(
        context: fixture.context,
        search: ServiceSearch(database: database, engine: engine)
    )

    let page = try await search.page(.init(query: "planning", limit: 40))

    #expect(texts(page.items) == ["Project planning garden"])
}

@Test func panelKeepsTheRemainingCopyWhenTheFirstOneGoesDuringAWait() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0)
    try fixture.screen(300)
    let database = fixture.context.database
    let first = try #require(
        try await fixture.search.results(.init(query: "planning")).items.first
    )
    try #require(first.similar == 1)
    let engine = DeletingEngine(onCall: 2) {
        _ = try database.deleteRecords(from: first.time, to: first.time.addingTimeInterval(1))
    }
    let search = PanelSearch(
        context: fixture.context,
        search: ServiceSearch(database: database, engine: engine)
    )

    let page = try await search.page(.init(query: "planning", limit: 40))

    #expect(page.items.count == 1)
    #expect(page.items.first?.time != first.time)
    #expect(page.items.first?.similar == 0)
}

@Test(arguments: 2...14)
func panelLaterPagesLeaveOutRowsDeletedBetweenTheirReads(call: Int) async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    for index in 0..<28 {
        try fixture.screen(Double(index) * 600, text: "planning entry number\(index)")
    }
    let database = fixture.context.database
    let engine = DeletingEngine(onCall: call) {
        _ = try database.deleteRecords(from: .distantPast, to: .distantFuture)
    }
    let search = PanelSearch(
        context: fixture.context,
        search: ServiceSearch(database: database, engine: engine)
    )
    var page = try await search.page(.init(query: "planning", limit: 5))
    while true {
        if await engine.calls >= call { #expect(page.items.isEmpty) }
        guard let next = page.next else { break }
        page = try await search.page(after: next)
    }
}
