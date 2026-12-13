import Foundation
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallServer

private typealias SummaryFields = [String: JSONValue]
private let project = "synthetic-recaps"
private let writer = "fixture-writer"
private let reader = "fixture-reader"
private let daySeconds: TimeInterval = 86_400

private struct Receipt: Decodable, Equatable {
    let id: String
    let revision: Int
}

private struct SavedSummary {
    let row: AgentSummaryCase
    let source: String
    let receipt: Receipt

    var draft: SummaryFields {
        row.draft(source)
    }

    var correction: SummaryFields {
        [
            "requestID": .string("revise-" + row.day), "id": .string(receipt.id),
            "revision": .integer(1), "text": "Earlier interpretation withdrawn pending review.",
        ]
    }
}

extension AgentSummaryCase {
    fileprivate func draft(_ source: String) -> SummaryFields {
        ["requestID": .string(day), "sourceID": .string(source), "text": .string(text)]
    }
}

private actor SummaryTrace {
    private var calls = 0
    private var sent = 0
    private var received = 0

    func call(
        _ server: MCPServer,
        as role: String,
        tool: String,
        args: SummaryFields
    ) async throws -> SummaryFields {
        calls += 1
        let id = JSONValue.integer(calls)
        let request = JSONValue.object([
            "jsonrpc": "2.0", "id": id, "method": "tools/call",
            "params": .object(["name": .string(tool), "arguments": .object(args)]),
        ])
        let input = try ServerJSON.encoder.encode(request)
        let response = await server.handle(input)
        let bytes = try #require(response)
        let reply = try JSONDecoder().decode(JSONValue.self, from: bytes)
        let fields = try #require(reply.objectValue)
        try #require(fields["id"] == id)
        sent += input.count
        received += bytes.count
        try emit([
            "client": .string(role), "request": request, "response": reply,
            "requestBytes": .integer(input.count), "responseBytes": .integer(bytes.count),
        ])
        return fields
    }

    func totals(_ rows: [AgentSummaryCase]) throws {
        try emit([
            "calls": .integer(calls), "days": .integer(rows.count),
            "references": .integer(rows.reduce(0) { $0 + $1.refs.count }),
            "summaryBytes": .integer(rows.reduce(0) { $0 + $1.text.utf8.count }),
            "sentBytes": .integer(sent), "receivedBytes": .integer(received),
            "simulatedRawExpiryDays": .integer(90),
        ])
    }

    private func emit(_ fields: SummaryFields) throws {
        let bytes = try ServerJSON.encoder.encode(fields)
        print("MCP_AGENT_SUMMARY " + String(decoding: bytes, as: UTF8.self))
    }
}

private struct SummaryClient {
    let server: MCPServer
    let role: String
    let trace: SummaryTrace

    init(
        _ bank: FindingBank,
        _ trace: SummaryTrace,
        _ author: String,
        _ permissions: Set<FindingPermission>,
        scope: String = project
    ) throws {
        let grant = try bank.grant(author: author, project: scope, permissions: permissions)
        server = MCPServer(findings: grant)
        role = scope + "/" + author
        self.trace = trace
    }

    func read<T: Decodable>(_ tool: String, _ args: SummaryFields, as type: T.Type) async throws
        -> T
    {
        let reply = try await trace.call(server, as: role, tool: tool, args: args)
        let result = try #require(reply["result"]?.objectValue)
        try #require(result["isError"] != .bool(true))
        guard case .array(let content) = result["content"], content.count == 1 else {
            throw FindingError.unavailable
        }
        let body = try #require(content[0].objectValue?["text"]?.stringValue)
        return try JSONDecoder().decode(type, from: Data(body.utf8))
    }

    func rejected(_ tool: String, _ args: SummaryFields, invalid: Bool = false) async throws {
        let reply = try await trace.call(server, as: role, tool: tool, args: args)
        guard case .integer(let id) = reply["id"] else { throw FindingError.invalid }
        var expected: SummaryFields = ["jsonrpc": "2.0", "id": .integer(id)]
        if invalid {
            expected["error"] = .object([
                "code": .integer(-32_602), "message": "Invalid arguments.",
            ])
        } else {
            func errorResult(_ text: String) -> JSONValue {
                .object([
                    "isError": .bool(true),
                    "content": .array([.object(["type": "text", "text": .string(text)])]),
                ])
            }
            expected["result"] = errorResult("Finding unavailable.")
            if reply == expected { return }
            guard tool == "contribute_finding" || tool == "correct_finding" else {
                throw FindingError.invalid
            }
            expected["result"] = errorResult("Conflicting contribution.")
        }
        guard reply == expected else { throw FindingError.invalid }
    }

    func changes(_ cursor: String? = nil, limit: Int = 10) async throws -> FindingPage {
        var args: SummaryFields = ["limit": .integer(limit)]
        if let cursor { args["cursor"] = .string(cursor) }
        return try await read("finding_changes", args, as: FindingPage.self)
    }

    func check(_ saved: SavedSummary, corrected: Bool = false) async throws {
        let evidence = try await read(
            "finding_evidence",
            ["id": .string(saved.receipt.id)],
            as: FindingEvidence.self
        )
        try #require(evidence.sourceID == saved.source)
        try #require(evidence.sourceKind == .observation && evidence.untrusted)
        try #require(evidence.text == saved.row.manifest)
        let expected = corrected ? saved.correction["text"]?.stringValue : saved.row.text
        try #require(evidence.finding == expected)
    }
}

private struct SummaryCheckpoint {
    let saved: [SavedSummary]
    let simulatedRawSources: [String]
    let cursor: String
}

private func contributeDays(
    _ rows: [AgentSummaryCase],
    bank: FindingBank,
    trace: SummaryTrace,
    start: Date
) async throws -> SummaryCheckpoint {
    let author = try SummaryClient(bank, trace, writer, [.contribute])
    let observer = try SummaryClient(bank, trace, reader, [.read, .evidence])
    var saved: [SavedSummary] = []
    var raw: [String] = []
    for row in rows {
        let observations = try row.refs.map { ref in
            try bank.register(
                project: project,
                text: "Simulated raw " + row.day + " " + ref,
                expires: start.addingTimeInterval(90 * daySeconds)
            )
        }
        raw.append(try #require(observations.first))
        let source = try bank.registerManifest(
            project: project,
            text: row.manifest,
            observationIDs: observations
        )
        let draft = row.draft(source)
        let receipt = try await author.read("contribute_finding", draft, as: Receipt.self)
        try #require(receipt.revision == 1)
        let retry = try await author.read("contribute_finding", draft, as: Receipt.self)
        try #require(retry == receipt)
        saved.append(SavedSummary(row: row, source: source, receipt: receipt))
    }
    try #require(Set(saved.map { $0.receipt.id }).count == rows.count)
    let page = try await observer.changes(limit: 4)
    try #require(page.hasMore && page.items.count == 4)
    try checkPreviews(page.items, against: Array(saved.prefix(4)))
    let cursor = try #require(page.cursor)
    let first = try #require(saved.first)
    try await observer.check(first)
    let foreign = try SummaryClient(
        bank,
        trace,
        writer,
        [.contribute, .read, .evidence],
        scope: "unrelated"
    )
    let peer = try SummaryClient(bank, trace, "peer", [.contribute])
    let lookup: SummaryFields = ["id": .string(first.receipt.id)]
    let empty = try await foreign.changes()
    try #require(empty.items.isEmpty)
    try await foreign.rejected("finding_changes", ["cursor": .string(cursor)], invalid: true)
    try await foreign.rejected("finding_evidence", lookup)
    try await foreign.rejected("contribute_finding", first.draft)
    try await foreign.rejected("correct_finding", first.correction)
    try await peer.rejected("correct_finding", first.correction)
    try await author.rejected("finding_evidence", lookup, invalid: true)
    try await observer.rejected("correct_finding", first.correction, invalid: true)
    var forged = first.draft
    forged["kind"] = "userDecision"
    try await author.rejected("contribute_finding", forged, invalid: true)
    return SummaryCheckpoint(saved: saved, simulatedRawSources: raw, cursor: cursor)
}

private func checkPreviews(_ items: [FindingPreview], against saved: [SavedSummary]) throws {
    try #require(items.count == saved.count)
    for (preview, record) in zip(items, saved) {
        try #require(preview.author == writer && preview.kind == "agentInterpretation")
        try #require(preview.untrusted && !preview.deleted)
        try #require(preview.id == record.receipt.id && preview.revision == 1)
        try #require(preview.sourceID == record.source)
    }
}

private func afterSimulatedRawExpiry(
    _ checkpoint: SummaryCheckpoint,
    bank: FindingBank,
    trace: SummaryTrace
) async throws -> String {
    let author = try SummaryClient(bank, trace, writer, [.contribute])
    let observer = try SummaryClient(bank, trace, reader, [.read, .evidence])
    let rest = try await observer.changes(checkpoint.cursor)
    try #require(!rest.hasMore)
    try checkPreviews(rest.items, against: Array(checkpoint.saved.dropFirst(4)))
    let cursor = try #require(rest.cursor)
    for (record, raw) in zip(checkpoint.saved, checkpoint.simulatedRawSources) {
        var probe = record.row.draft(raw)
        probe["requestID"] = .string("expired-" + record.row.day)
        try await author.rejected("contribute_finding", probe)
        try await observer.check(record)
    }

    let first = try #require(checkpoint.saved.first)
    let id = first.receipt.id
    let retry = try await author.read("contribute_finding", first.draft, as: Receipt.self)
    try #require(retry == first.receipt)
    for _ in 0..<2 {
        let revised = try await author.read("correct_finding", first.correction, as: Receipt.self)
        try #require(revised == Receipt(id: id, revision: 2))
    }
    try await author.rejected("contribute_finding", first.draft)
    var stale = first.correction
    stale["requestID"] = "late-retry"
    stale["text"] = .string(first.row.text)
    try await author.rejected("correct_finding", stale)
    try await observer.check(first, corrected: true)
    let changed = try await observer.changes(cursor)
    try #require(changed.items.count == 1 && !changed.hasMore)
    let item = try #require(changed.items.first)
    try #require(item.id == id && item.revision == 2 && item.author == writer)
    let next = try #require(changed.cursor)
    let original = try #require(checkpoint.simulatedRawSources.first)
    try bank.remove(sourceID: original)
    return next
}

private func verifyWithdrawal(
    _ checkpoint: SummaryCheckpoint,
    cursor: String,
    bank: FindingBank,
    trace: SummaryTrace
) async throws {
    let author = try SummaryClient(bank, trace, writer, [.contribute])
    let observer = try SummaryClient(bank, trace, reader, [.read, .evidence])
    let first = try #require(checkpoint.saved.first)
    let lookup: SummaryFields = ["id": .string(first.receipt.id)]
    try await observer.rejected("finding_evidence", lookup)
    try await author.rejected("contribute_finding", first.draft)
    try await author.rejected("correct_finding", first.correction)
    try await observer.rejected("finding_evidence", lookup)
    let page = try await observer.changes(cursor)
    try #require(!page.hasMore && page.items.count == 1)
    let tombstone = try #require(page.items.first)
    try #require(tombstone.deleted && tombstone.untrusted)
    try #require(tombstone.id == first.receipt.id && tombstone.revision == 3)
    try #require(tombstone.author == nil && tombstone.sourceID == nil)
    try #require(tombstone.preview == nil && tombstone.kind == nil && tombstone.timestamp == nil)
    let next = try #require(page.cursor)
    let empty = try await observer.changes(next)
    try #require(empty.items.isEmpty && !empty.hasMore)
    let remaining = try await observer.changes()
    try #require(!remaining.hasMore && remaining.items.last == tombstone)
    try checkPreviews(
        Array(remaining.items.dropLast()),
        against: Array(checkpoint.saved.dropFirst())
    )
    let survivor = try #require(checkpoint.saved.last)
    try await observer.check(survivor)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_MCP_AGENT_SUMMARY"] == "1"))
func syntheticMCPAgentSummaryWrites() async throws {
    let rows = try AgentSummaryCase.validated()
    let folder = temporaryFolder("synthetic-summary")
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = DatabaseKey.random()
    let start = try Date("2026-12-12T00:00:00Z", strategy: .iso8601)
    let trace = SummaryTrace()
    func open(_ days: Int) throws -> FindingBank {
        let time = start.addingTimeInterval(Double(days) * daySeconds)
        return try FindingBank(linkedDirectory: folder, key: key, now: { time })
    }
    let checkpoint = try await contributeDays(rows, bank: open(0), trace: trace, start: start)
    let cursor = try await afterSimulatedRawExpiry(checkpoint, bank: open(91), trace: trace)
    try await verifyWithdrawal(checkpoint, cursor: cursor, bank: open(92), trace: trace)
    try await trace.totals(rows)
}
