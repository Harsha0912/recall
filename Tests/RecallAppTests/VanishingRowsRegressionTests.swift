import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallServer
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallApp

private actor StepwiseDeletingEngine: EmbeddingEngine {
    private let base = HashingEmbeddingEngine()
    private let remove: @Sendable (Int) throws -> Void
    private var calls = 0
    private(set) var removed = 0
    nonisolated let modelID = HashingEmbeddingEngine().modelID
    nonisolated let dimensions = HashingEmbeddingEngine().dimensions
    nonisolated let maxCharacters = HashingEmbeddingEngine().maxCharacters

    init(remove: @escaping @Sendable (Int) throws -> Void) { self.remove = remove }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        calls += 1
        if calls.isMultiple(of: 2), removed < 3 {
            try remove(removed)
            removed += 1
        }
        return try await base.embed(texts, as: purpose)
    }
}

@Test func quickSearchLeavesOutRowsThatVanishDuringEveryRead() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let words = ["cedar", "garden", "harbor", "violet", "meadow"]
    for (index, word) in words.enumerated() {
        try fixture.screen(Double(index) * 600, text: "planning \(word)")
    }
    let database = fixture.context.database
    let start = fixture.start
    let engine = StepwiseDeletingEngine { index in
        let time = start.addingTimeInterval(Double(index) * 600)
        _ = try database.deleteRecords(from: time, to: time.addingTimeInterval(1))
    }
    let search = PanelSearch(
        context: fixture.context,
        search: ServiceSearch(database: database, engine: engine)
    )

    let page = try await search.page(.init(query: "planning", limit: 40))

    #expect(await engine.removed == 3)
    let shown = page.items.compactMap { item -> String? in
        guard case .screen(let moment) = item.source else { return nil }
        return moment.text
    }
    #expect(Set(shown) == ["planning violet", "planning meadow"])
}
