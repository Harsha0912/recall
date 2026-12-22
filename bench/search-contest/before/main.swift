import Darwin
import Foundation
import RecallCore
import RecallEmbeddings
@testable import RecallKit
@testable import RecallServer
@testable import RecallStorage

struct ContestKeys: KeyStore, Sendable {
    func readKey(named name: KeyName) throws -> Data? {
        Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &+ name.rawValue.count) })
    }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

struct HistoryRow: Decodable {
    let t: String
    let at, until: TimeInterval
    let app, title, url, stream, who, m: String?
    let text: String
}

struct AskedQuestion: Decodable {
    let id, q: String
    let from, to: TimeInterval
    let versions: [String]?
}

func milliseconds(since start: ContinuousClock.Instant) -> Double {
    ((ContinuousClock.now - start) / .milliseconds(1) * 100).rounded() / 100
}

func meaningModel(_ name: String) -> EmbeddingModel {
    name == "big" ? .bgeSmallEnglish : .potionBase8M
}

@available(macOS 15.0, *)
func engine(_ name: String, models: URL) async throws -> HuggingFaceEmbeddingEngine {
    let folder = ModelFolder(root: models)
    let model = meaningModel(name)
    if !folder.isDownloaded(model) { try await folder.download(model) }
    let engine = HuggingFaceEmbeddingEngine(model: model, folder: folder)
    try await engine.prepare()
    return engine
}

@available(macOS 15.0, *)
func load(_ history: URL, into folder: URL, model: String, models: URL) async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let database = try RecallDatabase.open(in: folder, keyStore: ContestKeys())
    let decoder = JSONDecoder()
    var clock = ContinuousClock.now
    guard let file = fopen(history.path, "r") else { fatalError("no history") }
    defer { fclose(file) }
    var buffer: UnsafeMutablePointer<CChar>?
    var capacity = 0
    defer { free(buffer) }
    var newest = 0.0
    var finished = false
    while !finished {
        try database.inTransaction {
            for _ in 0..<2_000 {
                let length = getline(&buffer, &capacity, file)
                guard length > 0, let line = buffer else {
                    finished = true
                    return
                }
                let row = try decoder.decode(HistoryRow.self, from: Data(bytes: line, count: length))
                let start = Date(timeIntervalSince1970: row.at)
                let end = Date(timeIntervalSince1970: row.until)
                newest = max(newest, row.until)
                if row.t == "s" {
                    try database.moments.insert(
                        Moment(
                            timestamp: start,
                            appName: row.app ?? "",
                            bundleID: "contest." + (row.app ?? "none"),
                            windowTitle: row.title ?? "",
                            url: row.url,
                            text: row.text,
                            source: .accessibility,
                            updatedAt: end
                        )
                    )
                } else {
                    try database.transcripts.insert(
                        TranscriptRecord(
                            stream: row.stream == "mic" ? .mic : .system,
                            startedAt: start,
                            endedAt: end,
                            speaker: row.who,
                            text: row.text
                        )
                    )
                }
            }
        }
    }
    print("LOAD ms", milliseconds(since: clock))
    clock = .now
    let settled = Date(timeIntervalSince1970: newest + 7 * 86_400)
    let made = try await EmbeddingIndexer(
        database: database,
        engine: try await engine(model, models: models),
        battery: .never
    ).indexAll(now: { settled })
    print("INDEX ms", milliseconds(since: clock), "rows", made)
    let counts = try database.embeddings.counts(model: meaningModel(model).id)
    print("ROWS", try database.moments.count(), try database.transcripts.count())
    print("INDEXED", counts.indexedMoments, counts.indexedTranscripts)
    try database.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
}

struct Outcome: Encodable {
    let id: String
    let ms: Double
    let reply: String
    let hits: [[Double]]
    let warned: Bool
}

func spot(_ item: SearchItem) -> [Double] {
    switch item.source {
    case .screen(let moment): [moment.timestamp.timeIntervalSince1970, 0]
    case .audio(let record): [record.startedAt.timeIntervalSince1970, 1]
    }
}

@available(macOS 15.0, *)
func ask(
    _ way: String,
    in folder: URL,
    questions: URL,
    output: URL,
    model: String,
    models: URL
) async throws {
    let database = try RecallDatabase.open(in: folder, keyStore: ContestKeys())
    let search = ServiceSearch(database: database, engine: try await engine(model, models: models))
    let queries = RecallQueries(
        database: database,
        searcher: search,
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let panel = PanelSearch(
        context: CaptureContext(
            config: RecallConfig(dataDirectory: folder),
            hardware: .heavy,
            database: database,
            mediaFiles: LazyMediaFiles(dataDirectory: folder, keyStore: ContestKeys())
        ),
        search: search
    )
    let statement = try database.database.prepare("SELECT max(timestamp) FROM moments")
    _ = try statement.step()
    let now = statement.date(at: 0).addingTimeInterval(60)
    let asked = try JSONDecoder().decode([AskedQuestion].self, from: Data(contentsOf: questions))
    let encoder = JSONEncoder()
    var lines = Data()
    for question in asked {
        let start = ContinuousClock.now
        let hits: [[Double]]
        switch way {
        case "people":
            let request = SearchRequest(query: question.q, limit: 40)
            hits = try await panel.results(request).items.prefix(10).map(spot)
        case "apps":
            let found = try await queries.search(
                QueryParameters(["q": question.q, "limit": "20"], now: now),
                answerLines: true,
                phrase: false
            )
            hits = found.results.prefix(10).map {
                [$0.startedAt.timeIntervalSince1970, $0.kind == .audio ? 1 : 0]
            }
        default: fatalError("way \(way)")
        }
        let outcome = Outcome(
            id: question.id,
            ms: milliseconds(since: start),
            reply: "",
            hits: hits,
            warned: false
        )
        lines.append(try encoder.encode(outcome))
        lines.append(10)
    }
    try lines.write(to: output)
    print("ASKED", way, asked.count)
}

setvbuf(stdout, nil, _IOLBF, 0)
let words = CommandLine.arguments
func path(_ index: Int) -> URL { URL(fileURLWithPath: words[index]) }
if #available(macOS 15.0, *) {
    switch words.count > 1 ? words[1] : "" {
    case "load":
        try await load(path(2), into: path(3), model: words[4], models: path(5))
    case "ask":
        try await ask(
            words[2],
            in: path(3),
            questions: path(4),
            output: path(5),
            model: words[6],
            models: path(7)
        )
    default:
        print("usage: SearchContest load HISTORY FOLDER MODEL MODELS")
        print("       SearchContest ask WAY FOLDER QUESTIONS OUTPUT MODEL MODELS")
        exit(2)
    }
} else {
    fatalError("macOS 15")
}
