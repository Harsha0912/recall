import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

struct SearchIndexReadinessTests {
    @Test(arguments: [false, true])
    func theEmptyIndexNoteTracksTheActiveModelAcrossDeletion(screen: Bool) async throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        let store = database.embeddings
        let model = fixture.engine.modelID
        let service = fixture.service()
        let query = SearchRequest(
            query: "absent",
            mode: .meaning,
            since: .distantPast,
            until: MeaningFixture.start
        )
        func check(empty: Bool) async throws {
            let answer = try await service.search(query)
            #expect(answer.items.isEmpty)
            #expect(answer.mode == .meaning)
            let counts = try store.counts(model: model)
            #expect((counts.indexedMoments + counts.indexedTranscripts == 0) == empty)
            if empty {
                #expect(answer.note?.contains("recall index run") == true)
            } else {
                #expect(answer.note == nil)
            }
        }
        try await check(empty: true)
        if screen {
            try fixture.addMoment("travel itinerary")
            let item = try #require(
                try store.pendingMoments(model: model, settledBefore: .distantFuture, limit: 1)
                    .first
            )
            try #require(try store.save([[1]], for: item, model: "other"))
            try #require(try store.markFailed(item, model: model))
            try await check(empty: true)
            _ = try store.clearFailures(model: model)
            try #require(try store.save([[1], [2]], for: item, model: model))
            try await check(empty: false)
            try database.moments.delete(from: .distantPast, to: .distantFuture)
        } else {
            try fixture.addTranscript("travel itinerary")
            let item = try #require(
                try store.pendingTranscripts(model: model, settledBefore: .distantFuture, limit: 1)
                    .first
            )
            try #require(try store.save([[1]], for: item, model: "other"))
            try #require(try store.markFailed(item, model: model))
            try await check(empty: true)
            _ = try store.clearFailures(model: model)
            try #require(try store.save([[1], [2]], for: item, model: model))
            try await check(empty: false)
            try database.transcripts.delete(from: .distantPast, to: .distantFuture)
        }
        try await check(empty: true)
    }
}
