import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import RecallTestSupport

struct MeaningFixture {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    let folder: URL
    let database: RecallDatabase
    let engine = HashingEmbeddingEngine()

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-meaning-tests-\(UUID().uuidString)")
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    }

    @discardableResult
    func addMoment(
        _ text: String,
        app: String = "Notes",
        title: String = "Untitled",
        minutes: Double = 0
    ) throws -> Moment {
        let moment = Moment(
            timestamp: Self.start.addingTimeInterval(minutes * 60),
            appName: app,
            bundleID: "com.example.\(app.lowercased())",
            windowTitle: title,
            text: text,
            source: .accessibility
        )
        try database.moments.insert(moment)
        return moment
    }

    @discardableResult
    func addTranscript(_ text: String, speaker: String? = "me", minutes: Double = 0) throws
        -> TranscriptRecord
    {
        let start = Self.start.addingTimeInterval(minutes * 60)
        return try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: start,
                endedAt: start.addingTimeInterval(5),
                speaker: speaker,
                text: text
            )
        )
    }

    func indexer() -> EmbeddingIndexer {
        EmbeddingIndexer(database: database, engine: engine, battery: .never)
    }

    @discardableResult
    func indexEverything() async throws -> Int {
        try await indexer().indexAll(now: { Self.start.addingTimeInterval(86_400) })
    }

    func service(engine: (any EmbeddingEngine)? = nil, useFake: Bool = true) -> SearchService {
        SearchService(
            database: database,
            engine: engine ?? (useFake ? self.engine : nil),
            unavailableReason: "No model in tests."
        )
    }
}

extension SearchItem {
    var text: String {
        switch source {
        case .screen(let moment): moment.text
        case .audio(let record): record.text
        }
    }
}
