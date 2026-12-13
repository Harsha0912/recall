import Foundation
import RecallCore
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private struct ContextSample: Encodable {
    let rows: Int
    let method: String
    let params: [String: JSONValue]
    let result: JSONValue
    let nanos: UInt64
}

private func sample(
    _ server: MCPServer,
    rows: Int,
    method: String,
    params: [String: JSONValue] = [:],
    marker: String = "MCP_SAMPLE"
) async throws {
    let request = JSONValue.object([
        "jsonrpc": .string("2.0"), "id": .integer(1), "method": .string(method),
        "params": .object(params),
    ])
    let bytes = try ServerJSON.encoder.encode(request)
    let start = DispatchTime.now().uptimeNanoseconds
    let reply = await server.handle(bytes)
    let nanos = DispatchTime.now().uptimeNanoseconds - start
    let value = try JSONDecoder().decode(JSONValue.self, from: #require(reply))
    let result = try #require(value.objectValue?["result"])
    try #require(result.objectValue?["isError"] != .bool(true))
    let sample = ContextSample(
        rows: rows,
        method: method,
        params: params,
        result: result,
        nanos: nanos
    )
    let encoded = try ServerJSON.encoder.encode(sample)
    print(marker + " " + String(decoding: encoded, as: UTF8.self))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_CONTEXT_COST"] == "1"))
func syntheticMCPContextCost() async throws {
    try await measureHistory(defaultSearch: false)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_DEFAULT_SEARCH_COST"] == "1"))
func syntheticMCPDefaultSearchCost() async throws {
    try await measureHistory(defaultSearch: true)
}

private func measureHistory(defaultSearch: Bool) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let server = MCPServer(
        queries: RecallQueries(
            database: db,
            searcher: ServiceSearch(database: db, engine: nil),
            control: RecordingControl(dataDirectory: folder),
            dataDirectory: folder
        )
    )
    let seed = [
        "Atlas handoff. Next step is to rotate logs.",
        "Atlas handoff. Next step is to rotate logs.",
        "Beacon rollout is Monday.",
        "Beacon correction. Rollout is Friday.",
        "Cedar proposal. Color is blue.",
        "Cedar proposal. Color is red.",
        "Delta decision. Region is north.",
        "Delta lunch order.",
    ]
    var inserted = 0
    for rows in [8, 128, 2048] {
        for index in inserted..<rows {
            let noise = index.isMultiple(of: 16) ? "Delta lunch order" : "Kitchen order"
            let text = index < seed.count ? seed[index] : "\(noise) number \(index)."
            let offset = index < seed.count ? index : -index
            try db.moments.insert(
                Moment(
                    timestamp: Date(timeIntervalSince1970: 1_735_689_600 + Double(offset * 60)),
                    appName: "Notebook",
                    bundleID: "example.notebook",
                    windowTitle: "Note \(index)",
                    text: text,
                    source: .accessibility
                )
            )
        }
        inserted = rows
        try #require(try db.moments.count() == rows)
        let projects = ["Atlas", "Beacon", "Cedar", "Delta", "Elm"]
        if defaultSearch {
            try await sampleDefaultSearch(server, rows: rows, queries: projects)
            continue
        }
        try await sample(server, rows: rows, method: "initialize")
        try await sample(server, rows: rows, method: "tools/list")
        try await sample(
            server,
            rows: rows,
            method: "tools/call",
            params: ["name": .string("get_current_context"), "arguments": .object([:])]
        )
        for _ in 0..<5 {
            for query in projects {
                try await sample(
                    server,
                    rows: rows,
                    method: "tools/call",
                    params: [
                        "name": .string("search"),
                        "arguments": .object(["q": .string(query), "limit": .integer(5)]),
                    ]
                )
            }
        }
    }
    guard defaultSearch else { return }

    var stress = (0..<24).map { index in
        let body = (0..<19).map { "field\(index)x\($0)" }.joined(separator: " ")
        return ("Report \(index)", "Common entry \(index). \(body)")
    }
    let escaped = String(repeating: "\"\\\t雪", count: 48)
    stress.append(("Quoted\n" + escaped, "Escaping " + escaped + " end"))
    stress.append(("Shared title", "Twins approved the green proposal."))
    stress.append(("Shared title", "Twins rejected the orange proposal."))
    for (index, entry) in stress.enumerated() {
        try db.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: 1_735_776_000 + Double(index * 60)),
                appName: "Notebook",
                bundleID: "example.notebook",
                windowTitle: entry.0,
                text: entry.1,
                source: .accessibility
            )
        )
    }
    let rows = inserted + stress.count
    try #require(try db.moments.count() == rows)
    try await sampleDefaultSearch(server, rows: rows, queries: ["Common", "Escaping", "Twins"])
}

private func sampleDefaultSearch(_ server: MCPServer, rows: Int, queries: [String]) async throws {
    for _ in 0..<5 {
        for query in queries {
            let q = JSONValue.string(query)
            for arguments in [["q": q], ["q": q, "limit": JSONValue.integer(20)]] {
                try await sample(
                    server,
                    rows: rows,
                    method: "tools/call",
                    params: ["name": .string("search"), "arguments": .object(arguments)],
                    marker: "MCP_DEFAULT_SAMPLE"
                )
            }
        }
    }
}
