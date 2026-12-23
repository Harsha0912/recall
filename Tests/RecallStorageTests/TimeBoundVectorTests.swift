import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing

@testable import RecallStorage

struct TimeBoundVectorTests {
    private let model = "range-test"
    private func time(_ seconds: Double) -> Date {
        Date(timeIntervalSince1970: 1_800_000_000 + seconds)
    }

    @Test func screenRangePreservesRowOrderWithSharedVectorsAndHiddenResults() throws {
        let database = try TempDatabase().openDatabase()
        let events = [
            (0.00, "A", "editor", "a.test"), (1.25, "B", "private", "b.test"),
            (2.50, "C", "editor", "hidden.test"), (3.75, "D", "editor", "d.test"),
            (5.00, "E", "other", "e.test"), (6.25, "F", "editor", "f.test"),
            (7.50, "G", "editor", "g.test"),
        ]
        for (second, text, bundle, site) in events {
            try database.moments.insert(
                makeMoment(
                    text,
                    app: "Notes",
                    bundleID: bundle,
                    url: "https://" + site,
                    at: time(second).timeIntervalSince1970
                )
            )
        }
        let store = database.embeddings
        let rows = try store.pendingMoments(model: model, settledBefore: .distantFuture, limit: 10)
        let indexed = Dictionary(uniqueKeysWithValues: rows.map { ($0.moment.text, $0) })
        let key = EmbeddingStore.chunkKey(model: model, text: "repeated")
        for name in ["G", "F", "C", "B", "A", "D", "E"] {
            let pending = try #require(indexed[name])
            let saved = try store.save(
                [ChunkVector(key: key, vector: name == "G" ? [0.25, -1] : nil)],
                for: pending,
                model: model
            )
            try #require(saved)
        }
        let masks = ShareFilter(
            bundleIDs: ["private"],
            hosts: ["hidden.test"],
            intervals: [AppHideInterval(bundleID: "editor", start: time(3), end: time(4))]
        )
        let shared = database.hiding(masks).embeddings
        func read(_ reader: EmbeddingStore, _ filter: VectorFilter) throws -> [String] {
            var names: [String] = []
            try reader.forEachMomentVector(model: model, filter: filter) { vector in
                #expect(vector.vector == [0.25, -1])
                #expect(vector.chunk == 0)
                let row = try #require(rows.first { $0.rowID == vector.ownerID })
                names.append(row.moment.text)
            }
            return names
        }
        let span = VectorFilter(since: time(0), until: time(7.5))
        #expect(try read(store, span) == ["F", "C", "B", "A", "D", "E"])
        #expect(try read(shared, span) == ["F", "A", "E"])
        #expect(
            try read(shared, VectorFilter(app: "editor", since: time(0), until: time(7.5))) == [
                "F", "A",
            ]
        )
        #expect(
            try read(shared, VectorFilter(app: "nOtEs", since: time(1), until: time(6.25))) == ["E"]
        )
        #expect(try read(shared, VectorFilter(since: time(0), until: time(0))).isEmpty)
        #expect(try read(shared, VectorFilter(since: time(7.5))) == ["G"])
        #expect(try read(shared, VectorFilter(until: time(5))) == ["A"])
        #expect(try read(shared, VectorFilter(since: time(7), until: time(1))).isEmpty)
    }

    @Test(arguments: [511, 512, 513, 1_029])
    func multipleChunksKeepTheirOriginalPageOrder(count: Int) throws {
        let database = try TempDatabase().openDatabase()
        let store = database.embeddings
        try database.moments.insert(makeMoment("shared range"))
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: time(0),
                endedAt: time(8),
                speaker: "Me",
                text: "testing"
            )
        )
        let moment = try #require(
            try store.pendingMoments(model: model, settledBefore: .distantFuture, limit: 1).first
        )
        let speech = try #require(
            try store.pendingTranscripts(model: model, settledBefore: .distantFuture, limit: 1)
                .first
        )
        let vectors = (0..<count).map { [Float($0)] }
        try #require(try store.save(vectors, for: moment, model: model))
        try #require(try store.save(vectors, for: speech, model: model))
        try #require(try store.save([[0.25]], for: moment, model: "other-model"))
        try #require(try store.save([[0.25]], for: speech, model: "other-model"))
        let query = VectorFilter(app: "notes", speaker: "me", since: time(0), until: time(1))
        var seen: [Int] = []
        try store.forEachMomentVector(model: model, filter: query) { seen.append($0.chunk) }
        #expect(seen == Array(0..<count))
        seen.removeAll()
        try store.forEachTranscriptVector(model: model, filter: query) { seen.append($0.chunk) }
        #expect(seen == Array(0..<count))
        for filter in [
            VectorFilter(speaker: "Other", since: time(0), until: time(8)),
            VectorFilter(since: time(1), until: time(2)),
            VectorFilter(since: time(-1), until: time(0)),
        ] {
            try store.forEachTranscriptVector(model: model, filter: filter) { _ in
                Issue.record("An excluded transcript entered the interval")
            }
        }
    }

    @Test func aFullPageAcceptsNewlyIndexedRowsOnlyAfterTheFirstPage() throws {
        let database = try TempDatabase().openDatabase()
        let store = database.embeddings
        try database.moments.insert(makeMoment("many"))
        try database.moments.insert(makeMoment("later"))
        let pending = try store.pendingMoments(
            model: model,
            settledBefore: .distantFuture,
            limit: 2
        )
        let first = try #require(pending.first { $0.moment.text == "many" })
        let second = try #require(pending.first { $0.moment.text == "later" })
        let count = EmbeddingStore.vectorPageSize
        let vectors = Array(repeating: [Float(1)], count: count)
        try #require(try store.save(vectors, for: first, model: model))
        var owners: [Int64] = []
        let filter = VectorFilter(since: time(-1), until: time(1))
        try store.forEachMomentVector(model: model, filter: filter) { row in
            owners.append(row.ownerID)
            if owners.count == 1 {
                let key = EmbeddingStore.chunkKey(model: model, text: "added")
                let chunk = ChunkVector(key: key, vector: [-0.5])
                try #require(try store.save([chunk], for: second, model: model))
            }
        }
        #expect(owners == Array(repeating: first.rowID, count: count) + [second.rowID])
    }

    @Test func aCallbackCanWriteWithTheOriginalShortRangeStillInFlight() throws {
        let database = try TempDatabase().openDatabase()
        let store = database.embeddings
        try database.moments.insert(makeMoment("first"))
        let pending = try #require(
            try store.pendingMoments(model: model, settledBefore: .distantFuture, limit: 1).first
        )
        try #require(try store.save([[1], [2]], for: pending, model: model))
        let filter = VectorFilter(since: time(-1), until: time(1))
        var visited = 0
        try store.forEachMomentVector(model: model, filter: filter) { _ in
            visited += 1
            guard visited == 1 else { return }
            let done = DispatchSemaphore(value: 0)
            let writer = Thread {
                defer { done.signal() }
                try? database.moments.insert(makeMoment("next"))
            }
            writer.start()
            #expect(done.wait(timeout: .now() + .seconds(longestWait)) == .success)
        }
        #expect(visited == 2)
        #expect(try database.moments.count() == 2)
    }
}
