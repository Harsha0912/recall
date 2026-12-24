import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallProcessTestSupport
import RecallServer
import RecallStorage
import Testing

@testable import RecallApp

struct SearchDay: Decodable {
    struct Event: Decodable {
        let id, kind, app, title, text, state: String
        let at: TimeInterval
        let stream: AudioStream?

        var time: Date { Date(timeIntervalSince1970: at) }

        func insert(in database: RecallDatabase) throws {
            guard state != "excluded", state != "paused" else { return }
            let end = time.addingTimeInterval(1)
            switch kind {
            case "screen":
                try database.moments.insert(
                    Moment(
                        timestamp: time,
                        appName: app,
                        bundleID: "fixture." + app,
                        windowTitle: title,
                        text: text,
                        source: .accessibility
                    )
                )
                if state != "active" {
                    let removed = try database.moments.delete(from: time, to: end)
                    try #require(removed == 1)
                }
            case "audio":
                try database.transcripts.insert(
                    TranscriptRecord(
                        stream: stream ?? .system,
                        startedAt: time,
                        endedAt: end,
                        text: text
                    )
                )
                if state != "active" {
                    let removed = try database.transcripts.delete(from: time, to: end)
                    try #require(removed == 1)
                }
            default:
                throw CocoaError(.fileReadCorruptFile)
            }
        }
    }

    struct Query: Decodable {
        let id, query: String
    }

    struct Row: Encodable {
        let id: String
        let hits: [String]
        let ms: Double
        let complete = true

        init(_ id: String, _ hits: [String], _ elapsed: Duration) {
            self.id = id
            self.hits = hits
            let time = elapsed.components
            ms = Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
        }
    }

    let version: Int
    let events: [Event]

    func seed(_ database: RecallDatabase) throws {
        try #require(version == 1)
        let active = events.filter { $0.state == "active" }
        try #require(active.count == 39)
        try #require(Set(active.map(\.time)).count == active.count)
        for event in events {
            try #require(
                ["active", "deleted", "superseded", "excluded", "paused"].contains(event.state)
            )
            try event.insert(in: database)
        }
        let screens = try database.moments.count()
        let transcripts = try database.transcripts.count()
        try #require(screens == 32 && transcripts == 7)
    }

    func identify(_ time: Date, _ kind: String, text: String? = nil) throws -> String {
        let event = try #require(events.first { $0.state == "active" && $0.time == time })
        try #require(event.kind == kind)
        if let text { try #require(event.text == text) }
        return event.id
    }

    func identify(_ item: SearchItem) throws -> String {
        switch item.source {
        case .screen(let row): return try identify(row.timestamp, "screen", text: row.text)
        case .audio(let row): return try identify(row.startedAt, "audio", text: row.text)
        }
    }

    static func call<Response: Decodable>(
        _ server: MCPServer,
        _ name: String,
        _ arguments: [String: Any]
    ) async throws -> Response {
        let request: [String: Any] = [
            "jsonrpc": "2.0", "method": "tools/call", "id": 1,
            "params": ["name": name, "arguments": arguments],
        ]
        let data = try JSONSerialization.data(withJSONObject: request)
        let response = try #require(await server.handle(data))
        let reply = try #require(try JSONSerialization.jsonObject(with: response) as? [String: Any])
        try #require(reply["id"] as? Int == 1)
        try #require(reply["error"] == nil)
        let result = try #require(reply["result"] as? [String: Any])
        try #require(result["isError"] as? Bool != true)
        let content = try #require(result["content"] as? [[String: Any]])
        try #require(content.count == 1)
        let text = try #require(content.first?["text"] as? String)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Response.self, from: Data(text.utf8))
    }

    func search(_ server: MCPServer, prompt: Query, mode: SearchMode) async throws -> [String] {
        let page: SearchReply = try await Self.call(
            server,
            "search",
            ["q": prompt.query, "limit": 5]
        )
        try #require(page.mode == mode && page.results.count <= 5)
        if page.note == SearchService.weakMatchNote { print("SEARCH_WEAK mcp \(prompt.id)") }
        return try page.results.map { hit in
            let id = try identify(hit.startedAt, hit.kind.rawValue)
            let event = try #require(events.first { $0.id == id })
            let snippet = hit.snippet.replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "…"))
            try #require(!snippet.isEmpty && event.text.contains(snippet))
            return id
        }
    }
}

private func searchDayEngine(in database: RecallDatabase) async throws -> (any EmbeddingEngine)? {
    guard let value = ProcessInfo.processInfo.environment["RECALL_SEARCH_DAY_MODEL"] else {
        return nil
    }
    let tier = try #require(HardwareTier(rawValue: value))
    let folder = ModelFolder(root: ModelFolder.standard().root) { _ in
        throw URLError(.notConnectedToInternet)
    }
    let engine = try #require(EmbeddingEngines.installedEngine(for: tier, folder: folder))
    let indexer = EmbeddingIndexer(database: database, engine: engine, battery: .never)
    try await indexer.indexAll(now: { Date(timeIntervalSince1970: 1_798_000_000) })
    let counts = try database.embeddings.counts(model: engine.modelID)
    try #require(counts.indexedMoments == 32 && counts.indexedTranscripts == 7)
    print("SEARCH_MODEL \(engine.modelID)")
    return engine
}

@Test func syntheticSearchDay() async throws {
    let folder = ScriptSandbox.repoRoot.appendingPathComponent("bench/search-day")
    let held = ProcessInfo.processInfo.environment["RECALL_SEARCH_DAY"] == "held"
    let prompts = folder.appendingPathComponent(held ? "held.json" : "requests.json")
    let decoder = JSONDecoder()
    let day = try decoder.decode(
        SearchDay.self,
        from: Data(contentsOf: folder.appendingPathComponent("day.json"))
    )
    let queries = try decoder.decode([SearchDay.Query].self, from: Data(contentsOf: prompts))
    try #require(queries.count == (held ? 8 : 16))
    let test = try PanelSearchFixture()
    defer { test.clean() }
    let context = test.context
    try day.seed(context.database)
    let engine = try await searchDayEngine(in: context.database)
    let mode: SearchMode = engine == nil ? .keyword : .hybrid
    let search = ServiceSearch(database: context.database, engine: engine)
    let panel = PanelSearch(context: context, search: search)
    let service = RecallQueries(
        database: context.database,
        searcher: search,
        control: RecordingControl(dataDirectory: context.dataDirectory),
        dataDirectory: context.dataDirectory
    )
    let server = MCPServer(queries: service)
    var panelRows: [SearchDay.Row] = []
    var mcpRows: [SearchDay.Row] = []
    for request in queries {
        let start = ContinuousClock.now
        let response = try await panel.results(.init(query: request.query, limit: 40))
        let elapsed = start.duration(to: .now)
        try #require(response.mode == mode)
        if response.note == SearchService.weakMatchNote { print("SEARCH_WEAK panel \(request.id)") }
        let sourceIDs = try response.items.map(day.identify)
        panelRows.append(.init(request.id, sourceIDs, elapsed))
        let sent = ContinuousClock.now
        let hits = try await day.search(server, prompt: request, mode: mode)
        mcpRows.append(.init(request.id, hits, sent.duration(to: .now)))
    }
    for (path, rows) in [("panel", panelRows), ("mcp", mcpRows)] {
        let data = try JSONEncoder().encode(rows)
        print("SEARCH_DAY \(path) \(String(decoding: data, as: UTF8.self))")
    }
}
