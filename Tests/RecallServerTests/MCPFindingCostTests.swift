import Foundation
import RecallStorage
import Testing

@testable import RecallServer

private typealias CostFields = [String: JSONValue]

private struct FindingSample: Encodable {
    let rows: Int
    let role: String
    let method: String
    let params: CostFields
    let result: CostFields
    let nanos: UInt64
}

private struct CostClient {
    let server: MCPServer
    let rows: Int
    let role: String

    @discardableResult
    func measure(
        _ name: String,
        _ args: CostFields = [:],
        sources: [String: String] = [:]
    ) async throws -> CostFields {
        let setup = name == "initialize" || name == "tools/list"
        let method = setup ? name : "tools/call"
        let params: CostFields = setup ? [:] : ["name": .string(name), "arguments": .object(args)]
        let request = JSONValue.object([
            "jsonrpc": .string("2.0"), "id": .integer(1), "method": .string(method),
            "params": .object(params),
        ])
        let bytes = try ServerJSON.encoder.encode(request)
        let start = DispatchTime.now().uptimeNanoseconds
        let reply = await server.handle(bytes)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        let value = try JSONDecoder().decode(JSONValue.self, from: #require(reply))
        var result = try #require(value.objectValue?["result"]?.objectValue)
        try #require(result["isError"] != .bool(true))
        if !setup {
            guard case .array(let content) = result["content"], content.count == 1 else {
                throw FindingError.unavailable
            }
            let body = try #require(content.first?.objectValue?["text"]?.stringValue)
            let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(body.utf8))
            result = try #require(decoded.objectValue)
            if name == "finding_evidence" {
                let source = try #require(result["sourceID"]?.stringValue)
                let expected = try #require(sources[source])
                guard result.removeValue(forKey: "text") == .string(expected) else {
                    throw FindingError.conflict
                }
            }
        }
        let sample = FindingSample(
            rows: rows,
            role: role,
            method: method,
            params: params,
            result: result,
            nanos: elapsed
        )
        print(
            "FINDING_SAMPLE "
                + String(decoding: try ServerJSON.encoder.encode(sample), as: UTF8.self)
        )
        return result
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_FINDING_COST"] == "1"))
func syntheticMCPFindingCost() async throws {
    for rows in [8, 128, 2048] {
        try await findingTrial(rows: rows)
    }
}

private func findingTrial(rows: Int) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bank = try FindingBank(directory: folder, key: DatabaseKey.random())
    let project = "notebook"
    let author = try bank.grant(author: "A", project: project, permissions: [.contribute])
    let peer = try bank.grant(author: "C", project: project, permissions: [.contribute])
    let consumer = try bank.grant(author: "B", project: project, permissions: [.read, .evidence])
    let writer = CostClient(server: MCPServer(findings: author), rows: rows, role: "A")
    let second = CostClient(server: MCPServer(findings: peer), rows: rows, role: "C")
    let reader = CostClient(server: MCPServer(findings: consumer), rows: rows, role: "B")
    for client in [writer, second, reader] {
        try await client.measure("initialize")
        try await client.measure("tools/list")
    }
    let outside = try bank.grant(author: "A", project: "outside", permissions: [.contribute])
    let hidden = try bank.register(project: "outside", text: "Elm", expires: .distantFuture)
    _ = try outside.contribute(requestID: "outside", sourceID: hidden, text: "Elm outside")
    for index in (8..<rows).reversed() {
        let topic = index.isMultiple(of: 16) ? "Delta lunch order" : "Kitchen order"
        let text = "\(topic) number \(index)."
        let id = try bank.register(project: project, text: text, expires: .distantFuture)
        _ = try author.contribute(requestID: "old-\(index)", sourceID: id, text: text)
    }
    let notes = [
        "Atlas handoff. Next step is to rotate logs.",
        "Atlas handoff. Next step is to rotate logs.",
        "Beacon rollout is Monday.",
        "Beacon correction. Rollout is Friday.",
        "Cedar proposal. Color is blue.",
        "Cedar proposal. Color is red.",
        "Delta decision. Region is north.",
        "Delta lunch order.",
    ]
    var sources: [String: String] = [:]
    for index in notes.indices where index != 3 {
        let note = index == 2 ? notes[3] : notes[index]
        let source = try bank.register(
            project: project,
            text: "Original: " + note,
            expires: .distantFuture
        )
        sources[source] = "Original: " + note
        let args: CostFields = [
            "requestID": .string("create-\(index)"), "sourceID": .string(source),
            "text": .string(notes[index]),
        ]
        let client = index == 5 ? second : writer
        let receipt = try await client.measure("contribute_finding", args)
        if index == 0 {
            let retry = try await client.measure("contribute_finding", args)
            try #require(retry == receipt)
        }
        if index == 2 {
            let id = try #require(receipt["id"])
            try await writer.measure(
                "correct_finding",
                [
                    "requestID": .string("revise-2"), "id": id, "revision": .integer(1),
                    "text": .string(notes[3]),
                ]
            )
        }
    }
    for _ in 0..<5 {
        for query in ["Atlas", "Beacon", "Cedar", "Delta", "Elm"] {
            let page = try await reader.measure("search_findings", ["q": .string(query)])
            guard case .array(let hits) = page["items"] else { throw FindingError.unavailable }
            var seen = Set<String>()
            for item in hits {
                let hit = try #require(item.objectValue)
                let preview = try #require(hit["preview"]?.stringValue)
                if query == "Elm" || preview.contains("lunch order")
                    || !seen.insert(preview).inserted
                {
                    continue
                }
                let id = try #require(hit["id"])
                try await reader.measure("finding_evidence", ["id": id], sources: sources)
            }
        }
    }
}
