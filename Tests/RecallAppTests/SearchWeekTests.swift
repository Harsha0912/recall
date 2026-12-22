import CryptoKit
import Foundation
import RecallCore
import RecallEmbeddings
import RecallServer
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallApp
@testable import RecallKit

private struct SearchWeek: Decodable {
    struct Screen: Decodable {
        let id, app, title, text: String
        let url: String?
        let at, until: TimeInterval
    }

    struct Speech: Decodable {
        let id, speaker, text: String
        let stream: AudioStream
        let at, end: TimeInterval
    }

    struct Question: Decodable {
        let id, q: String
        let target: [String]
    }

    let screens: [Screen]
    let speech: [Speech]
    let questions: [Question]

    func seed(_ database: RecallDatabase) throws -> [PanelRowKey: String] {
        var names: [PanelRowKey: String] = [:]
        for row in screens {
            let moment = Moment(
                timestamp: Date(timeIntervalSince1970: row.at),
                appName: row.app,
                bundleID: "fixture." + row.app,
                windowTitle: row.title,
                url: row.url,
                text: row.text,
                source: .accessibility,
                updatedAt: Date(timeIntervalSince1970: row.until)
            )
            try database.moments.insert(moment)
            names[.screen(moment.id)] = row.id
        }
        for row in speech {
            let saved = try database.transcripts.insert(
                TranscriptRecord(
                    stream: row.stream,
                    startedAt: Date(timeIntervalSince1970: row.at),
                    endedAt: Date(timeIntervalSince1970: row.end),
                    speaker: row.speaker,
                    text: row.text
                )
            )
            names[.audio(saved.id)] = row.id
        }
        return names
    }
}

private struct RecordedVectors: EmbeddingEngine {
    struct Missing: Error {}

    let modelID: String
    let dimensions: Int
    let maxCharacters: Int
    private let vectors: [Data: Data]

    init(file: URL, model: EmbeddingModel) throws {
        modelID = model.id
        dimensions = model.dimensions
        maxCharacters = model.maxCharacters
        let data = try Data(contentsOf: file)
        let size = 16 + dimensions
        try #require(!data.isEmpty && data.count % size == 0)
        var vectors: [Data: Data] = [:]
        for start in stride(from: 0, to: data.count, by: size) {
            vectors[Data(data[start..<start + 16])] = Data(data[start + 16..<start + size])
        }
        self.vectors = vectors
    }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        try texts.map { text in
            let key = SHA256.hash(data: Data((purpose.rawValue + "\n" + text).utf8)).prefix(16)
            guard let stored = vectors[Data(key)] else { throw Missing() }
            return VectorMath.normalized(stored.map { Float(Int8(bitPattern: $0)) })
        }
    }
}

private struct SearchWeekRow: Encodable {
    let id: String
    let hits: [[String]]
    let warned: Bool
    let ms: Double
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_SEARCH_WEEK"] != nil))
func generatedSearchWeek() async throws {
    let environment = ProcessInfo.processInfo.environment
    let file = URL(fileURLWithPath: try #require(environment["RECALL_SEARCH_WEEK"]))
    let output = URL(fileURLWithPath: try #require(environment["RECALL_SEARCH_WEEK_OUT"]))
    let week = try JSONDecoder().decode(SearchWeek.self, from: Data(contentsOf: file))
    let test = try PanelSearchFixture()
    defer { test.clean() }
    let database = test.context.database
    let names = try week.seed(database)
    var engine: (any EmbeddingEngine)?
    if let vectors = environment["RECALL_SEARCH_WEEK_VECTORS"] {
        let recorded = try RecordedVectors(
            file: URL(fileURLWithPath: vectors),
            model: environment["RECALL_SEARCH_WEEK_MODEL"] == "small"
                ? .potionBase8M : .bgeSmallEnglish
        )
        let last = try #require(week.screens.map(\.until).max())
        let end = Date(timeIntervalSince1970: last + 7 * 86_400)
        try await EmbeddingIndexer(database: database, engine: recorded, battery: .never)
            .indexAll(now: { end })
        let counts = try database.embeddings.counts(model: recorded.modelID)
        try #require(counts.indexedMoments == week.screens.count)
        try #require(counts.indexedTranscripts == week.speech.count)
        engine = recorded
    }
    let search = ServiceSearch(database: database, engine: engine)
    let panel = PanelSearch(context: test.context, search: search)
    let mode: SearchMode = engine == nil ? .keyword : .hybrid
    var rows: [String: [SearchWeekRow]] = [:]
    for question in week.questions {
        for client in ["panel", "mcp"] {
            let start = ContinuousClock.now
            let response: SearchResponse
            if client == "panel" {
                response = try await panel.results(.init(query: question.q, limit: 40))
            } else {
                var request = SearchRequest(query: question.q, limit: 10)
                request.groupsRepeatedSpeech = true
                response = try await search.localSearch(request)
            }
            let time = start.duration(to: .now).components
            try #require(response.mode == mode)
            let hits = try response.items.prefix(10).map { item in
                try ([item.rowKey] + item.groupedScreenIDs.map(PanelRowKey.screen)).map {
                    try #require(names[$0])
                }
            }
            rows[client, default: []].append(
                SearchWeekRow(
                    id: question.id,
                    hits: hits,
                    warned: response.note == SearchService.weakMatchNote,
                    ms: Double(time.seconds) * 1_000 + Double(time.attoseconds) / 1e15
                )
            )
        }
    }
    try JSONEncoder().encode(rows).write(to: output)
}

private struct SearchTrial: Decodable {
    let name: String
    var bonus: Float?
    var power: Float?
    var lines: Int?
    var fewest: Int?
    var rarity: Bool?
    var lead: Float?
    var k: Double?
    var repeats: Bool?
    var small: Float?
    var tenfold: Float?
    var plain: Bool?
    var hours: Double?

    func apply() {
        WordShare.bonus = bonus ?? 0.3
        WordShare.power = power ?? 3
        WordShare.nearbyLines = lines ?? 2
        WordShare.fewestWords = fewest ?? 1
        WordShare.rarity = rarity ?? false
        SearchService.speechLead = lead ?? 0.03
        RankFusion.k = k ?? 10
        Diversify.movesRepeats = repeats ?? true
        MeaningSearch.plain = plain ?? false
        if let small, let tenfold {
            MeaningSearch.tried = (small: small, perTenfold: tenfold)
        } else {
            MeaningSearch.tried = nil
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_SEARCH_TRIALS"] != nil))
func generatedSearchTrials() async throws {
    let environment = ProcessInfo.processInfo.environment
    let file = URL(fileURLWithPath: try #require(environment["RECALL_SEARCH_TRIALS"]))
    let output = URL(fileURLWithPath: try #require(environment["RECALL_SEARCH_WEEK_OUT"]))
    let list = URL(fileURLWithPath: try #require(environment["RECALL_SEARCH_TRIAL_LIST"]))
    let trials = try JSONDecoder().decode([SearchTrial].self, from: Data(contentsOf: list))
    let week = try JSONDecoder().decode(SearchWeek.self, from: Data(contentsOf: file))
    let test = try PanelSearchFixture()
    defer { test.clean() }
    let database = test.context.database
    let names = try week.seed(database)
    let recorded = try RecordedVectors(
        file: URL(fileURLWithPath: try #require(environment["RECALL_SEARCH_WEEK_VECTORS"])),
        model: environment["RECALL_SEARCH_WEEK_MODEL"] == "small" ? .potionBase8M : .bgeSmallEnglish
    )
    let last = try #require(week.screens.map(\.until).max())
    let end = Date(timeIntervalSince1970: last + 7 * 86_400)
    try await EmbeddingIndexer(database: database, engine: recorded, battery: .never)
        .indexAll(now: { end })
    let search = ServiceSearch(database: database, engine: recorded)
    let times = Dictionary(
        week.screens.map { ($0.id, $0.at) } + week.speech.map { ($0.id, $0.at) },
        uniquingKeysWith: { first, _ in first }
    )
    let all = times.values.sorted()
    var rows: [String: [SearchWeekRow]] = [:]
    for trial in trials {
        trial.apply()
        for (number, question) in week.questions.enumerated() {
            var request = SearchRequest(query: question.q, limit: 10)
            request.groupsRepeatedSpeech = true
            if let hours = trial.hours {
                let other = all[(number * 7_919) % all.count]
                let middle = question.target.first.flatMap { times[$0] } ?? other
                request.since = Date(timeIntervalSince1970: middle - hours * 1_800)
                request.until = Date(timeIntervalSince1970: middle + hours * 1_800)
            }
            let start = ContinuousClock.now
            let response = try await search.localSearch(request)
            let time = start.duration(to: .now).components
            let hits = try response.items.prefix(10).map { item in
                try ([item.rowKey] + item.groupedScreenIDs.map(PanelRowKey.screen)).map {
                    try #require(names[$0])
                }
            }
            rows[trial.name, default: []].append(
                SearchWeekRow(
                    id: question.id,
                    hits: hits,
                    warned: response.note == SearchService.weakMatchNote,
                    ms: Double(time.seconds) * 1_000 + Double(time.attoseconds) / 1e15
                )
            )
        }
    }
    try JSONEncoder().encode(rows).write(to: output)
}
