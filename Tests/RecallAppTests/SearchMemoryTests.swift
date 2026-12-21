import CryptoKit
import Darwin
import Foundation
import RecallCore
import RecallKit
import RecallServer
import RecallStorage
import Testing

@testable import RecallApp

private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private struct MemoryFixture: Decodable {
    let before, delayed: [SearchDay.Event]
    let queries: [SearchDay.Query]
    let since, until: TimeInterval
}

private struct MemoryHit: Encodable {
    let at: TimeInterval
    let source, sha256: String

    init(_ time: Date, _ source: String, _ text: String) {
        at = time.timeIntervalSince1970
        self.source = source
        sha256 = digest(Data(text.replacingOccurrences(of: "**", with: "").utf8))
    }

    init(_ item: SearchItem) {
        switch item.source {
        case .screen(let row): self.init(row.timestamp, "screen." + row.appName, item.snippet)
        case .audio(let row): self.init(row.startedAt, "audio." + row.stream.rawValue, item.snippet)
        }
    }

    init(_ hit: SearchResult) {
        let origin = hit.kind == .screen ? hit.app : hit.stream
        self.init(hit.startedAt, hit.kind.rawValue + "." + (origin ?? ""), hit.snippet)
    }
}

private struct MemoryRow: Encodable {
    let path, phase, id: String
    let ns: UInt64
    let hits: [MemoryHit]
}

private struct MemoryReport: Encodable {
    let split, fixture: String
    let peakRSSBytes: Int
    let rows: [MemoryRow]
}

private func checkScript(_ name: String, input: URL? = nil, args: [String] = []) async throws {
    let status = try await offTheTestThreads {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        let script = ScriptSandbox.repoRoot.appendingPathComponent("scripts/" + name)
        process.arguments = ["-IB", script.path] + args
        let file = try input.map { try FileHandle(forReadingFrom: $0) }
        defer { try? file?.close() }
        process.standardInput = file ?? FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
    try #require(status == 0)
}

private func searchMemory(_ split: String) async throws {
    let file = ScriptSandbox.repoRoot.appendingPathComponent("bench/search-memory/\(split).json")
    let data = try Data(contentsOf: file)
    let fixture = try JSONDecoder().decode(MemoryFixture.self, from: data)
    let test = try PanelSearchFixture()
    defer { test.clean() }
    let context = test.context
    let panel = test.search
    let shared = context.database.hiding(ShareFilter(bundleIDs: ["fixture.Vault"]))
    let service = RecallQueries(
        database: shared,
        searcher: ServiceSearch(database: shared, engine: nil),
        control: RecordingControl(dataDirectory: context.dataDirectory),
        dataDirectory: context.dataDirectory
    )
    let server = MCPServer(queries: service)
    let window: [String: Any] = [
        "since": Date(timeIntervalSince1970: fixture.since).ISO8601Format(),
        "until": Date(timeIntervalSince1970: fixture.until).ISO8601Format(),
        "micOnly": true,
    ]
    var rows: [MemoryRow] = []
    for (phase, events) in [("before", fixture.before), ("after", fixture.delayed)] {
        for event in events { try event.insert(in: context.database) }
        let start = DispatchTime.now().uptimeNanoseconds
        let page: RecordPage = try await SearchDay.call(server, "get_transcript", window)
        let ns = DispatchTime.now().uptimeNanoseconds - start
        try #require(!page.hasMore)
        let speech = page.entries.map {
            MemoryHit($0.startedAt, $0.kind.rawValue + "." + ($0.stream ?? ""), $0.text)
        }
        rows.append(.init(path: "mic", phase: phase, id: "window", ns: ns, hits: speech))
        for query in fixture.queries {
            let local = DispatchTime.now().uptimeNanoseconds
            let response = try await panel.results(.init(query: query.query, limit: 40))
            let panelNS = DispatchTime.now().uptimeNanoseconds - local
            try #require(response.mode == .keyword)
            rows.append(
                .init(
                    path: "panel",
                    phase: phase,
                    id: query.id,
                    ns: panelNS,
                    hits: response.items.map(MemoryHit.init)
                )
            )
            let sent = DispatchTime.now().uptimeNanoseconds
            let reply: SearchReply = try await SearchDay.call(
                server,
                "search",
                ["q": query.query, "limit": 5]
            )
            let mcpNS = DispatchTime.now().uptimeNanoseconds - sent
            try #require(reply.mode == .keyword && reply.results.count <= 5)
            rows.append(
                .init(
                    path: "mcp",
                    phase: phase,
                    id: query.id,
                    ns: mcpNS,
                    hits: reply.results.map(MemoryHit.init)
                )
            )
        }
    }
    var usage = rusage()
    let measured = getrusage(RUSAGE_SELF, &usage)
    try #require(measured == 0)
    let report = MemoryReport(
        split: split,
        fixture: digest(data),
        peakRSSBytes: usage.ru_maxrss,
        rows: rows
    )
    let encoded = try JSONEncoder().encode(report)
    let line = "SEARCH_MEMORY_V1 \(String(decoding: encoded, as: UTF8.self))"
    print(line)
    let input = context.dataDirectory.appendingPathComponent("evidence.jsonl")
    try Data(line.utf8).write(to: input)
    try await checkScript(
        "score_search_memory.py",
        input: input,
        args: split == "held" ? ["--held"] : []
    )
}

@Test func syntheticSearchMemory() async throws {
    try await searchMemory("base")
}

@Test func heldSearchMemoryAndControls() async throws {
    try await searchMemory("held")
    try await checkScript("test_score_search_memory.py")
}
