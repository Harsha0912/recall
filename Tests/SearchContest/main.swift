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

@available(macOS 15.0, *)
struct Resized: EmbeddingEngine {
    let base: HuggingFaceEmbeddingEngine
    let maxCharacters: Int
    var modelID: String { base.modelID }
    var dimensions: Int { base.dimensions }
    func prepare() async throws { try await base.prepare() }
    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        try await base.embed(texts, as: purpose)
    }
}

func isSpeech(_ item: SearchItem) -> Bool {
    if case .audio = item.source { return true }
    return false
}

func names(_ item: SearchItem) -> [String] {
    switch item.source {
    case .screen(let moment):
        return ([moment.id] + item.groupedScreenIDs).map { "screen " + $0.uuidString }
    case .audio(let record):
        return ["speech \(record.id ?? -1)"]
    }
}

func speechFirstOnTies(_ items: [SearchItem]) -> [SearchItem] {
    let order: [Int] = items.indices.sorted { (one: Int, two: Int) -> Bool in
        if items[one].score != items[two].score { return items[one].score > items[two].score }
        let first = isSpeech(items[one])
        if first != isSpeech(items[two]) { return first }
        return one < two
    }
    return order.map { items[$0] }
}

let pieceSize = ProcessInfo.processInfo.environment["CONTEST_PIECE"].flatMap(Int.init)

struct Outcome: Encodable {
    let id: String
    let ms: Double
    let reply: String
    let hits: [[Double]]
    let warned: Bool
}

enum Gauge {
    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    static func peak() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.ledger_phys_footprint_peak) / 1_048_576 : 0
    }
}

let looks: [String: (mode: SearchMode, kind: SearchKind, limit: Int)] = [
    "rank": (.hybrid, .all, 10),
    "label": (.hybrid, .all, 10),
    "keyword": (.keyword, .all, 10),
    "fair": (.hybrid, .all, 10),
    "deep": (.hybrid, .all, 100),
    "heard": (.hybrid, .audio, 10),
    "heardwords": (.keyword, .audio, 100),
    "heardmeaning": (.meaning, .audio, 100),
    "seenwords": (.keyword, .screen, 100),
    "seenmeaning": (.meaning, .screen, 100),
]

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
func sized(_ name: String, models: URL) async throws -> any EmbeddingEngine {
    let base = try await engine(name, models: models)
    if let pieceSize { return Resized(base: base, maxCharacters: pieceSize) }
    return base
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
        engine: try await sized(model, models: models),
        battery: .never
    ).indexAll(now: { settled })
    print("INDEX ms", milliseconds(since: clock), "rows", made)
    let counts = try database.embeddings.counts(model: meaningModel(model).id)
    print("ROWS", try database.moments.count(), try database.transcripts.count())
    print("INDEXED", counts.indexedMoments, counts.indexedTranscripts)
    try database.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    let bytes = try database.databaseBytes()
    print("BYTES text", bytes.text, "vectors", bytes.vectors)
}

@available(macOS 15.0, *)
func index(_ folder: URL, model: String, models: URL) async throws {
    let clock = ContinuousClock.now
    let database = try RecallDatabase.open(in: folder, keyStore: ContestKeys())
    let statement = try database.database.prepare("SELECT max(updated_at) FROM moments")
    _ = try statement.step()
    let settled = statement.date(at: 0).addingTimeInterval(7 * 86_400)
    let made = try await EmbeddingIndexer(
        database: database,
        engine: try await sized(model, models: models),
        battery: .never
    ).indexAll(now: { settled })
    let counts = try database.embeddings.counts(model: meaningModel(model).id)
    print("UPDATED ms", milliseconds(since: clock), "rows", made)
    print("INDEXED", counts.indexedMoments, counts.indexedTranscripts)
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
    let engine = try await sized(model, models: models)
    let search = ServiceSearch(database: database, engine: engine)
    let queries = RecallQueries(
        database: database,
        searcher: search,
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
    let server = MCPServer(queries: queries)
    let statement = try database.database.prepare("SELECT max(timestamp) FROM moments")
    _ = try statement.step()
    let now = statement.date(at: 0).addingTimeInterval(60)
    let clock = AskTool.Clock(now: now, zone: .gmt)
    let doors = Doors(database: database, search: search, queries: queries, folder: folder, now: now)
    let dayTimes = way == "days" ? try DayTimes(database) : nil
    let asked = try JSONDecoder().decode([AskedQuestion].self, from: Data(contentsOf: questions))
    let encoder = JSONEncoder()
    var lines = Data()
    let rest = Gauge.footprint()
    for question in asked {
        var hits: [[Double]] = []
        var reply = ""
        var warned = false
        let start = ContinuousClock.now
        if way == "trace" {
            hits = try await traced(question, database: database, engine: engine)
        } else if way == "people" {
            hits = try await doors.people(question.q)
        } else if mergeWays.contains(way) {
            hits = try await doors.merged(way, question)
        } else if way == "days" {
            hits = try await doors.days(question, database: database, engine: engine, times: dayTimes!)
        } else if way == "each" {
            hits = try await doors.each(question)
        } else if way == "scored" {
            hits = try await doors.scored(question.q)
        } else if way == "allpeople" {
            hits = try await doors.people(question.q, 100)
        } else if way == "allapps" {
            hits = try await doors.apps(question.q, 100)
        } else if way == "apps" {
            hits = try await doors.apps(question.q)
        } else if let look = looks[way] {
            var request = SearchRequest(
                query: question.q,
                mode: look.mode,
                kind: look.kind,
                limit: look.limit
            )
            request.groupsRepeatedSpeech = true
            let response = try await search.localSearch(request)
            warned = response.note == SearchService.weakMatchNote
            var items = response.items
            if way == "fair" {
                items = speechFirstOnTies(items)
            }
            hits = items.map { item in
                switch item.source {
                case .screen(let moment):
                    [moment.timestamp.timeIntervalSince1970, 0]
                case .audio(let record):
                    [record.startedAt.timeIntervalSince1970, 1]
                }
            }
            if way == "label" {
                let all = try await search.localSearch(
                    SearchRequest(query: question.q, mode: .keyword, kind: .all, limit: 5_000)
                )
                let worded = Set(all.items.flatMap(names))
                hits = zip(hits, items).map { hit, item in
                    hit + [
                        item.foundBy.contains(.keyword) ? 1 : 0,
                        names(item).contains(where: worded.contains) ? 1 : 0,
                    ]
                }
            }
        } else if way.hasPrefix("times"), let budget = Int(way.dropFirst(5)) {
            let found = try await queries.search(
                QueryParameters(["q": question.q, "limit": "20"]),
                answerLines: true,
                phrase: false,
                groupsRepeatedSpeech: true
            )
            reply = Joined(database: queries.database, budget: budget, window: 60).times(found)
        } else if way.hasPrefix("both"), let budget = Int(way.dropFirst(4)) {
            let found = try await queries.search(
                QueryParameters(["q": question.q, "limit": "20"]),
                answerLines: true,
                phrase: false,
                groupsRepeatedSpeech: true
            )
            let joined = Joined(database: queries.database, budget: budget, window: 60)
            reply = try joined.both(found, query: question.q)
        } else if way.hasPrefix("joined"), let budget = Int(way.dropFirst(6)) {
            let found = try await queries.search(
                QueryParameters(["q": question.q, "limit": "20"]),
                answerLines: true,
                phrase: false,
                groupsRepeatedSpeech: true
            )
            reply = try Joined(database: queries.database, budget: budget, window: 60)
                .reply(found, query: question.q)
        } else {
            var arguments: [String: Any] = ["q": question.q]
            if way.hasPrefix("limit"), let limit = Int(way.dropFirst(5)) { arguments["limit"] = limit }
            switch way {
            case "search": break
            case "full": arguments["limit"] = 20
            case "five": arguments["limit"] = 5
            case "evidence": arguments["format"] = "evidence"
            case "ask": break
            default: if !way.hasPrefix("limit") { fatalError("way \(way)") }
            }
            let body: [String: Any] = [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": way == "ask" ? "ask" : "search", "arguments": arguments],
            ]
            let message = try JSONSerialization.data(withJSONObject: body)
            let answer = await AskTool.$clock.withValue(clock) { await server.handle(message) }
            let value = try JSONDecoder().decode(JSONValue.self, from: answer ?? Data())
            guard case .array(let content)? = value.objectValue?["result"]?.objectValue?["content"],
                let text = content.first?.objectValue?["text"]?.stringValue
            else { fatalError("no reply \(way)") }
            if value.objectValue?["result"]?.objectValue?["isError"] == .bool(true) {
                fatalError("error reply \(way) \(text.prefix(200))")
            }
            reply = text
        }
        let outcome = Outcome(
            id: question.id,
            ms: milliseconds(since: start),
            reply: reply,
            hits: hits,
            warned: warned
        )
        lines.append(try encoder.encode(outcome))
        lines.append(10)
    }
    try lines.write(to: output)
    print("ASKED", way, asked.count, "restMB", Int(rest), "peakMB", Int(Gauge.peak()))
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
    case "index":
        try await index(path(2), model: words[3], models: path(4))
    case "safety":
        try await safety(in: path(2))
    default:
        print("usage: SearchContest load HISTORY FOLDER MODEL MODELS")
        print("       SearchContest index FOLDER MODEL MODELS")
        print("       SearchContest ask WAY FOLDER QUESTIONS OUTPUT MODEL MODELS")
        exit(2)
    }
} else {
    fatalError("macOS 15")
}
