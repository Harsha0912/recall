import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private struct BenchDay: Decodable {
    struct Event: Decodable {
        let id, kind, app, title, text, state: String
        let at: TimeInterval
        let stream: AudioStream?

        var time: Date { Date(timeIntervalSince1970: at) }
    }

    let version: Int
    let events: [Event]

    func seed(_ database: RecallDatabase) throws {
        try #require(version == 1)
        for event in events where event.state != "excluded" && event.state != "paused" {
            let end = event.time.addingTimeInterval(1)
            if event.kind == "screen" {
                try database.moments.insert(
                    Moment(
                        timestamp: event.time,
                        appName: event.app,
                        bundleID: "fixture." + event.app,
                        windowTitle: event.title,
                        text: event.text,
                        source: .accessibility
                    )
                )
                if event.state != "active" {
                    try #require(try database.moments.delete(from: event.time, to: end) == 1)
                }
            } else {
                try database.transcripts.insert(
                    TranscriptRecord(
                        stream: event.stream ?? .system,
                        startedAt: event.time,
                        endedAt: end,
                        text: event.text
                    )
                )
                if event.state != "active" {
                    try #require(try database.transcripts.delete(from: event.time, to: end) == 1)
                }
            }
        }
        try #require(try database.moments.count() == 32)
        try #require(try database.transcripts.count() == 7)
    }

    func identify(kind: String, startedAt: String) throws -> String {
        let time = try #require(QueryParameters.date(from: startedAt))
        if time.timeIntervalSince1970 < BenchDay.noiseEnd {
            return "noise-\(Int(time.timeIntervalSince1970))"
        }
        let event = try #require(
            events.first { $0.state == "active" && $0.kind == kind && $0.time == time }
        )
        return event.id
    }

    static let noiseEnd: TimeInterval = 1_795_000_000

    static func noise(_ count: Int, in database: RecallDatabase) throws {
        let vocabulary = [
            "review", "test", "plan", "launch", "delivery", "note", "gate", "card", "checklist",
            "update", "draft", "final", "team", "meeting", "budget", "schedule", "build", "report",
            "status", "issue", "design", "copy", "map", "room", "access", "crew", "pier", "banner",
            "panel", "date", "bin", "parcel", "message", "send", "courtyard", "method", "visitor",
            "instruction", "bell", "proposal", "decision", "corrected", "recommend", "museum",
        ]
        var random = SeededGenerator(seed: 0x5EED_A5C)
        let apps = ["Notes", "Safari", "Mail", "Messages", "Slack"]
        for index in 0..<count {
            let words = (0..<8).map { _ in vocabulary.randomElement(using: &random) ?? "" }
            let app = apps.randomElement(using: &random) ?? "Notes"
            let time = Date(timeIntervalSince1970: noiseEnd - Double(count - index) * 30)
            if index.isMultiple(of: 5) {
                try database.transcripts.insert(
                    TranscriptRecord(
                        stream: .system,
                        startedAt: time,
                        endedAt: time.addingTimeInterval(3),
                        text: words.joined(separator: " ") + " item \(index)"
                    )
                )
            } else {
                try database.moments.insert(
                    Moment(
                        timestamp: time,
                        appName: app,
                        bundleID: "noise." + app,
                        windowTitle: words.prefix(3).joined(separator: " "),
                        text: words.joined(separator: " ") + " item \(index)",
                        source: .accessibility
                    )
                )
            }
        }
    }
}

private struct BenchPrompt: Decodable {
    let id, question, query: String
}

private struct BenchRow: Encodable {
    let id: String
    let hits: [String]
    let ms: Double
    let complete = true
}

private struct NoiseRow: Encodable {
    let id: String
    let hits: [String]
    let ms: Double
    let weak: Bool
    let complete = true
}

private struct BenchCost: Encodable {
    let id: String
    let bytes: Int
    let weak: Bool
    let count: Int
    var lookups: Int?
    var meaning: Int?
    var checks: Int?
}

private func requiredZone(_ identifier: String) -> TimeZone {
    guard let zone = TimeZone(identifier: identifier) else {
        preconditionFailure("This system has no \(identifier) time zone, which the bench needs.")
    }
    return zone
}

private let benchClock = AskTool.Clock(
    now: Date(timeIntervalSince1970: 1_797_000_000),
    zone: requiredZone("UTC")
)

private func benchEngine(_ database: RecallDatabase) async throws -> (any EmbeddingEngine)? {
    guard let path = ProcessInfo.processInfo.environment["RECALL_ASK_BENCH_MODEL"], !path.isEmpty
    else { return nil }
    let folder = ModelFolder(
        root: URL(fileURLWithPath: path),
        fetch: { _ in throw CocoaError(.fileNoSuchFile) }
    )
    let engine = try #require(EmbeddingEngines.installedEngine(for: .heavy, folder: folder))
    let indexer = EmbeddingIndexer(database: database, engine: engine, battery: .never)
    try await indexer.indexAll(now: { Date(timeIntervalSince1970: 1_900_000_000) })
    let counts = try database.embeddings.counts(model: engine.modelID)
    try #require(counts.indexedMoments == (try database.moments.count()))
    try #require(counts.indexedTranscripts == (try database.transcripts.count()))
    return engine
}

private func askCost(_ text: String, queries: RecallQueries) async throws -> (Int, Int, Int) {
    try await AskTool.$clock.withValue(benchClock) {
        let scope = AskTool.Scope(kind: .all, app: nil, since: nil, until: nil)
        let question = AskQuestion(text, now: benchClock.now, zone: benchClock.zone)
        let found = try await AskTool.find(text, question, scope: scope, limit: 5, queries: queries)
        let answer = try AskTool.recheck(found, limit: 5, scope: scope, in: queries.database)
        return (answer.lookups, answer.meaningCalls, answer.checks)
    }
}

private func benchCall(_ server: MCPServer, _ tool: String, _ arguments: [String: JSONValue])
    async throws -> (text: String, bytes: Int)
{
    let request = JSONValue.object([
        "jsonrpc": "2.0", "id": .integer(1), "method": "tools/call",
        "params": .object(["name": .string(tool), "arguments": .object(arguments)]),
    ])
    let data = try ServerJSON.encoder.encode(request)
    let reply = try #require(
        await AskTool.$clock.withValue(benchClock) { await server.handle(data) }
    )
    let value = try JSONDecoder().decode(JSONValue.self, from: reply)
    let result = try #require(value.objectValue?["result"]?.objectValue)
    try #require(result["isError"] != .bool(true))
    guard case .array(let content)? = result["content"] else {
        throw CocoaError(.coderInvalidValue)
    }
    try #require(content.count == 1)
    let text = try #require(content.first?.objectValue?["text"]?.stringValue)
    return (text, reply.count)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_ASK_BENCH"] != nil))
func askBenchSearchDay() async throws {
    let split = ProcessInfo.processInfo.environment["RECALL_ASK_BENCH"] ?? ""
    try #require(["base", "held"].contains(split))
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let folder = root.appendingPathComponent("bench/search-day")
    let day = try JSONDecoder().decode(
        BenchDay.self,
        from: Data(contentsOf: folder.appendingPathComponent("day.json"))
    )
    let prompts = try JSONDecoder().decode(
        [BenchPrompt].self,
        from: Data(
            contentsOf: folder.appendingPathComponent(
                split == "held" ? "held.json" : "requests.json"
            )
        )
    )
    let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: data) }
    let database = try RecallDatabase.open(in: data, keyStore: InMemoryKeyStore())
    try day.seed(database)
    let noise = Int(ProcessInfo.processInfo.environment["RECALL_ASK_BENCH_NOISE"] ?? "") ?? 0
    if noise > 0 { try BenchDay.noise(noise, in: database) }
    let engine = try await benchEngine(database)
    print("ASK_ENGINE " + (engine?.modelID ?? "none"))
    let queries = RecallQueries(
        database: database,
        searcher: ServiceSearch(database: database, engine: engine),
        control: RecordingControl(dataDirectory: data),
        dataDirectory: data
    )
    let server = MCPServer(queries: queries)
    let repeats = Int(ProcessInfo.processInfo.environment["RECALL_ASK_BENCH_REPEATS"] ?? "") ?? 5
    var variants: [(name: String, tool: String, text: (BenchPrompt) -> String)] = [
        ("search-question", "search", { $0.question }),
        ("search-query", "search", { $0.query }),
        (
            "search-terms", "search",
            { prompt in
                let read = AskQuestion(
                    prompt.question,
                    now: .now,
                    zone: requiredZone("UTC")
                )
                let words = read.phrases.map(\.search) + read.terms.map(\.search)
                return words.isEmpty ? prompt.question : words.joined(separator: " ")
            }
        ),
    ]
    if MCPTools.names.contains("ask") {
        variants += [
            ("ask-question", "ask", { $0.question }),
            ("ask-query", "ask", { $0.query }),
        ]
    }
    for variant in variants {
        var rows: [BenchRow] = []
        var noisy: [NoiseRow] = []
        var costs: [BenchCost] = []
        for prompt in prompts {
            let arguments: [String: JSONValue] = [
                "q": .string(variant.text(prompt)), "limit": .integer(5),
            ]
            var times: [Double] = []
            var first: (text: String, bytes: Int)?
            for _ in 0..<max(1, repeats) {
                let start = ContinuousClock.now
                let answer = try await benchCall(server, variant.tool, arguments)
                let elapsed = start.duration(to: .now).components
                times.append(
                    Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
                )
                if let first { try #require(first.text == answer.text) } else { first = answer }
            }
            let answer = try #require(first)
            let reply = try #require(
                try JSONDecoder().decode(JSONValue.self, from: Data(answer.text.utf8)).objectValue
            )
            guard case .array(let results)? = reply["results"] else {
                throw CocoaError(.coderInvalidValue)
            }
            try #require(results.count <= 5)
            let hits = try results.map { item in
                let fields = try #require(item.objectValue)
                return try day.identify(
                    kind: try #require(fields["kind"]?.stringValue),
                    startedAt: try #require(fields["startedAt"]?.stringValue)
                )
            }
            let weak =
                reply["weak"] == .bool(true)
                || (reply["note"]?.stringValue?.hasPrefix("No close match") ?? false)
            times.sort()
            let ms = times[times.count / 2]
            if noise > 0 {
                noisy.append(NoiseRow(id: prompt.id, hits: hits, ms: ms, weak: weak))
            } else {
                rows.append(BenchRow(id: prompt.id, hits: hits, ms: ms))
            }
            var cost = BenchCost(id: prompt.id, bytes: answer.bytes, weak: weak, count: hits.count)
            if variant.tool == "ask" {
                let spent = try await askCost(variant.text(prompt), queries: queries)
                cost.lookups = spent.0
                cost.meaning = spent.1
                cost.checks = spent.2
            }
            costs.append(cost)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let line =
            noise > 0
            ? "ASK_NOISE_ROWS \(variant.name) "
                + String(decoding: try encoder.encode(noisy), as: UTF8.self)
            : "ASK_BENCH \(variant.name) "
                + String(decoding: try encoder.encode(rows), as: UTF8.self)
        print(line)
        print(
            "ASK_COST \(variant.name) " + String(decoding: try encoder.encode(costs), as: UTF8.self)
        )
    }
}
