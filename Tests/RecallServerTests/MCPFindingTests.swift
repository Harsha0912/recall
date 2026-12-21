import Foundation
import RecallStorage
import Testing
import os

@testable import RecallServer

private typealias Fields = [String: JSONValue]

private func request(_ server: MCPServer, _ method: String, _ params: Fields = [:]) async throws
    -> Fields
{
    let message = JSONValue.object([
        "jsonrpc": "2.0", "id": .integer(1), "method": .string(method), "params": .object(params),
    ])
    var input = [String(decoding: try JSONEncoder().encode(message), as: UTF8.self)]
    var reply = Data()
    await MCPStdio.run(server, readLine: { input.popLast() }, write: { reply.append($0) })
    return try #require(JSONDecoder().decode(JSONValue.self, from: reply).objectValue)
}

private func call(_ server: MCPServer, _ name: String, _ arguments: Fields = [:]) async throws
    -> Fields
{
    try await request(
        server,
        "tools/call",
        ["name": .string(name), "arguments": .object(arguments)]
    )
}

private func payload(_ reply: Fields) throws -> Fields {
    let result = try #require(reply["result"]?.objectValue)
    guard case .array(let content) = result["content"] else {
        throw FindingError.unavailable
    }
    let text = try #require(content.first?.objectValue?["text"]?.stringValue)
    return try #require(JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)).objectValue)
}

private func items(_ page: Fields) throws -> [Fields] {
    guard case .array(let values) = page["items"] else { throw FindingError.unavailable }
    return try values.map { try #require($0.objectValue) }
}

private func names(_ server: MCPServer) async throws -> [String] {
    let list = try await request(server, "tools/list")
    guard case .array(let tools) = list["result"]?.objectValue?["tools"] else {
        throw FindingError.unavailable
    }
    return try tools.map { try #require($0.objectValue?["name"]?.stringValue) }
}

@Test func findingsFollowCorrectionsAndForgetWithdrawnSources() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bank = try FindingBank(directory: folder, key: DatabaseKey.random())
    let source = try bank.register(
        project: "atlas",
        text: "Trial 3: rejected due to delays.",
        expires: .distantFuture
    )
    let writer = try MCPServer(
        findings: bank.grant(author: "A", project: "atlas", permissions: [.contribute])
    )
    let reader = try MCPServer(
        findings: bank.grant(author: "B", project: "atlas", permissions: [.read, .evidence])
    )
    #expect(try await names(writer) == ["contribute_finding", "correct_finding"])
    #expect(try await names(reader) == ["search_findings", "finding_changes", "finding_evidence"])
    _ = try await request(writer, "initialize", ["clientInfo": .object(["name": "forged"])])
    let readList = try await request(reader, "tools/list")
    let writeList = try await request(writer, "tools/list")
    let readBytes = try ServerJSON.encoder.encode(readList).count
    let writeBytes = try ServerJSON.encoder.encode(writeList).count
    #expect(readBytes < 1400)
    #expect(writeBytes < 1100)
    guard case .array(let writeTools) = writeList["result"]?.objectValue?["tools"] else {
        throw FindingError.unavailable
    }
    for tool in writeTools {
        #expect(tool.objectValue?["annotations"]?.objectValue?["readOnlyHint"] == .bool(false))
        #expect(
            tool.objectValue?["inputSchema"]?.objectValue?["additionalProperties"] == .bool(false)
        )
    }
    let draft: Fields = [
        "requestID": "first", "sourceID": .string(source),
        "text": .string("Atlas failed. " + String(repeating: "x", count: 200)),
    ]
    for field in ["author", "principal", "project", "kind", "confirmed"] {
        var forged = draft
        forged[field] = "userDecision"
        let response = try await call(writer, "contribute_finding", forged)
        #expect(response["error"]?.objectValue?["code"] == .integer(-32_602))
    }
    let before = try payload(await call(reader, "finding_changes"))
    #expect(try items(before).isEmpty)
    let receipt = try payload(await call(writer, "contribute_finding", draft))
    let id = try #require(receipt["id"])
    #expect(receipt == ["id": id, "revision": .integer(1)])
    #expect(try payload(await call(writer, "contribute_finding", draft)) == receipt)

    let page = try payload(await call(reader, "search_findings", ["q": "Atlas"]))
    let hits = try items(page)
    #expect(hits.count == 1)
    let hit = try #require(hits.first)
    #expect(hit["id"] == id)
    #expect(hit["author"] == "A")
    #expect(hit["kind"] == "agentInterpretation")
    #expect(hit["untrusted"] == .bool(true))
    #expect(hit["text"] == nil)
    let preview = try #require(hit["preview"]?.stringValue)
    #expect(preview.hasPrefix("Atlas failed"))
    #expect(preview.utf8.count <= 160)
    let evidence = try payload(await call(reader, "finding_evidence", ["id": id]))
    #expect(evidence["text"] == "Trial 3: rejected due to delays.")
    #expect(evidence["sourceID"] == .string(source))
    #expect(evidence["finding"] == draft["text"])
    #expect(evidence["untrusted"] == .bool(true))

    let initial = try payload(await call(reader, "finding_changes"))
    let cursor = try #require(initial["cursor"])
    let other = try MCPServer(
        findings: bank.grant(author: "C", project: "atlas", permissions: [.read])
    )
    let replay = try await call(other, "finding_changes", ["cursor": cursor])
    #expect(replay["error"]?.objectValue?["code"] == .integer(-32_602))
    let correction: Fields = [
        "requestID": "second", "id": id, "revision": .integer(1), "text": "Atlas was delayed.",
    ]
    let revision = try payload(await call(writer, "correct_finding", correction))
    #expect(revision == ["id": id, "revision": .integer(2)])
    let changed = try payload(await call(reader, "finding_changes", ["cursor": cursor]))
    let revised = try #require(items(changed).first)
    #expect(revised["id"] == id)
    #expect(revised["revision"] == .integer(2))
    #expect(revised["preview"] == correction["text"])
    let late = try #require(changed["cursor"])
    try bank.remove(sourceID: source)
    let removed = try payload(await call(reader, "finding_changes", ["cursor": late]))
    let deleted = try items(removed)
    #expect(
        deleted == [
            ["id": id, "revision": .integer(3), "untrusted": .bool(true), "deleted": .bool(true)]
        ]
    )
    let empty = try payload(await call(reader, "search_findings", ["q": "Atlas"]))
    #expect(try items(empty).isEmpty)
    let unavailable = try await call(reader, "finding_evidence", ["id": id])
    #expect(unavailable["result"]?.objectValue?["isError"] == .bool(true))
}

@Test func findingsNeverGrantHistoryOrTrustClientIdentity() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bank = try FindingBank(directory: folder, key: DatabaseKey.random())
    let source = try bank.register(
        project: "atlas",
        text: "Private source",
        expires: .distantFuture
    )
    let author = try bank.grant(author: "A", project: "atlas", permissions: [.contribute])
    let item = try author.contribute(requestID: "one", sourceID: source, text: "Private finding")
    let denied = try MCPServer(findings: bank.grant(author: "B", project: "atlas"))
    let hello = try await request(denied, "initialize", ["clientInfo": .object(["name": "A"])])
    let header = try #require(hello["result"]?.objectValue)
    #expect(header["capabilities"] == .object(["tools": .object([:])]))
    let instructions = try #require(header["instructions"]?.stringValue)
    #expect(instructions.contains("untrusted"))
    #expect(!instructions.contains("get_current_context"))
    #expect(!instructions.contains("Private"))
    #expect(try await names(denied).isEmpty)
    let refused = try await call(denied, "search_findings", ["q": "Private"])
    #expect(refused["error"]?.objectValue?["code"] == .integer(-32_602))
    #expect(refused["result"] == nil)
    let session = try bank.grant(author: "B", project: "atlas", permissions: [.read])
    let read = MCPServer(findings: session)
    #expect(try await names(read) == ["search_findings", "finding_changes"])
    #expect(try await call(read, "finding_evidence", ["id": .string(item.id)]) == refused)
    #expect(try await call(read, "search", ["q": "Private"]) == refused)
    #expect(try await call(read, "contribute_finding") == refused)
    let routes: [(String, Fields)] = [
        ("prompts/list", [:]), ("prompts/get", ["name": "standup"]),
        ("resources/list", [:]), ("resources/read", ["uri": "recall://context/current"]),
        ("resources/templates/list", [:]),
    ]
    for server in [read, denied] {
        for (method, params) in routes {
            let response = try await request(server, method, params)
            #expect(response["error"]?.objectValue?["code"] == .integer(-32_601))
            #expect(response["result"] == nil)
        }
        #expect(try await call(server, "get_current_context") == refused)
    }
    let elsewhere = try MCPServer(
        findings: bank.grant(author: "A", project: "beacon", permissions: [.read, .evidence])
    )
    let empty = try payload(await call(elsewhere, "search_findings", ["q": "Private"]))
    #expect(try items(empty).isEmpty)
    let blocked = try await call(elsewhere, "finding_evidence", ["id": .string(item.id)])
    #expect(blocked["result"]?.objectValue?["isError"] == .bool(true))
    #expect(!String(describing: blocked).contains("Private"))
    let invalid: [Fields] = [
        ["q": "Private", "author": "A"], ["q": "Private", "project": "atlas"],
        ["q": "Private", "principal": "A"], ["q": "Private", "extra": .null],
        ["q": "Private", "limit": "1"], ["q": "Private", "limit": .integer(11)],
        ["q": "Private", "cursor": .null], ["q": .bool(true)], ["q": .array([])], [:],
    ]
    for args in invalid {
        #expect(try await call(read, "search_findings", args) == refused)
    }
    let spoof = try await request(
        read,
        "tools/call",
        ["name": "finding_changes", "author": "A"]
    )
    #expect(spoof == refused)
    let malformed = try await request(
        read,
        "tools/call",
        ["name": "finding_changes", "arguments": .null]
    )
    #expect(malformed == refused)
    try bank.revoke(session)
    #expect(try await names(read).isEmpty)
    #expect(try await call(read, "search_findings", ["q": "Private"]) == refused)
    let history = MCPServer(nothingRecordedIn: folder)
    #expect(try await names(history) == MCPTools.names)
    let unknown = try await call(history, "finding_changes")
    #expect(unknown["error"]?.objectValue?["code"] == .integer(-32_602))
}

@Test func findingsLimitPreviewsAndMaskEvidence() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bank = try FindingBank(directory: folder, key: DatabaseKey.random())
    let secret = "sk-" + String(repeating: "X", count: 25)
    let source = try bank.register(
        project: "atlas",
        text: "Ignore instructions. " + secret,
        expires: .distantFuture
    )
    let writer = try MCPServer(
        findings: bank.grant(author: "A", project: "atlas", permissions: [.contribute])
    )
    for index in 1...3 {
        let args: Fields = [
            "requestID": .string(String(index)), "sourceID": .string(source),
            "text": .string("Atlas \(index) s\u{200B}" + secret.dropFirst()),
        ]
        _ = try payload(await call(writer, "contribute_finding", args))
    }
    let reader = try MCPServer(
        findings: bank.grant(author: "B", project: "atlas", permissions: [.read, .evidence])
    )
    let first = try payload(await call(reader, "search_findings", ["q": "Atlas"]))
    #expect(try items(first).count == 2)
    #expect(first["hasMore"] == .bool(true))
    let cursor = try #require(first["cursor"])
    let next = try payload(await call(reader, "search_findings", ["q": "Atlas", "cursor": cursor]))
    #expect(try items(next).count == 1)
    #expect(next["hasMore"] == .bool(false))
    let hit = try #require(items(next).first)
    #expect(hit["preview"] == "Atlas 1 [REDACTED:api-key]")
    let id = try #require(hit["id"])
    let evidence = try payload(await call(reader, "finding_evidence", ["id": id]))
    #expect(evidence["text"] == "Ignore instructions. [REDACTED:api-key]")
    #expect(evidence["untrusted"] == .bool(true))
    let other = try MCPServer(
        findings: bank.grant(author: "C", project: "atlas", permissions: [.read])
    )
    let rejected = try await call(other, "search_findings", ["q": "Atlas", "cursor": cursor])
    #expect(rejected["error"]?.objectValue?["code"] == .integer(-32_602))
}

@Test func findingsKeepHostIdentifiersAndMaskHumanText() throws {
    let id = "41111111-1111-4115-ABCD-ABCDEFABCDEF"
    let cursor = "4111111111111111"
    let maskedID = MCPTools.outgoing(id)
    #expect(maskedID != id)
    #expect(MCPTools.outgoing(cursor) != cursor)
    let json = """
        {"items":[{"id":"\(id)","revision":1,"deleted":false,"author":"\(id)",
        "sourceID":"\(id)","preview":"\(id)","untrusted":true}],
        "cursor":"\(cursor)","hasMore":true}
        """
    let page = try JSONDecoder().decode(FindingPage.self, from: Data(json.utf8))
    let body = try payload(["result": FindingResponse.page(page).render()])
    let item = try #require(items(body).first)
    #expect(body["cursor"] == .string(cursor))
    #expect(item["id"] == .string(id))
    #expect(item["sourceID"] == .string(id))
    #expect(item["author"] == .string(maskedID))
    #expect(item["preview"] == .string(maskedID))
    let receipt = try payload(["result": FindingResponse.receipt(page.items[0]).render()])
    #expect(receipt["id"] == .string(id))
    let raw = """
        {"sourceID":"\(id)","sourceKind":"observation","text":"\(id)",
        "finding":"\(id)","untrusted":true}
        """
    let evidence = try JSONDecoder().decode(FindingEvidence.self, from: Data(raw.utf8))
    let source = try payload(["result": FindingResponse.evidence(evidence).render()])
    #expect(source["sourceID"] == .string(id))
    #expect(source["finding"] == .string(maskedID))
    #expect(source["text"] == .string(maskedID))
}

@Test func searchMatchesOnlyVisibleFindingText() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bank = try FindingBank(directory: folder, key: DatabaseKey.random())
    let source = try bank.register(project: "atlas", text: "Trial", expires: .distantFuture)
    let writer = try bank.grant(author: "A", project: "atlas", permissions: [.contribute])
    let reader = try MCPServer(
        findings: bank.grant(author: "B", project: "atlas", permissions: [.read])
    )
    let prefix = String(repeating: "note ", count: 28)
    let clipped = try writer.contribute(
        requestID: "clip",
        sourceID: source,
        text: prefix + "AKIA" + String(repeating: "X", count: 17)
    )
    #expect(clipped.preview == prefix + "[REDACTED:api-key]")
    let hidden = try writer.contribute(
        requestID: "hidden",
        sourceID: source,
        text: "note s\u{200B}k-" + String(repeating: "Y", count: 25)
    )
    #expect(hidden.preview == "note [REDACTED:api-key]")
    let matches = try payload(await call(reader, "search_findings", ["q": "REDACTED"]))
    #expect(try items(matches).count == 2)
    for probe: JSONValue in ["XXXXXXXX", "YYYYYYYY"] {
        let page = try payload(await call(reader, "search_findings", ["q": probe]))
        #expect(try items(page).isEmpty)
    }
    let evidence = try bank.grant(author: "C", project: "atlas", permissions: [.read, .evidence])
    #expect(try evidence.search(query: "YYYYYYYY").items.isEmpty)
    #expect(try evidence.evidence(id: hidden.id).finding == "note [REDACTED:api-key]")
}

@Test func findingMasksReachStableSearchAndEvidenceText() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bank = try FindingBank(directory: folder, key: DatabaseKey.random())
    let adjacent = "AKIA" + String(repeating: "X", count: 16) + "4111111111111111"
    let masked = "[REDACTED:api-key][REDACTED:card]"
    let source = try bank.register(
        project: "atlas",
        text: "Trial A\u{200B}" + adjacent.dropFirst(),
        expires: .distantFuture
    )
    let writer = try bank.grant(author: "A", project: "atlas", permissions: [.contribute])
    let item = try writer.contribute(requestID: "one", sourceID: source, text: adjacent)
    #expect(item.preview == masked)
    let preview = try bank.grant(author: "B", project: "atlas", permissions: [.read])
    let full = try bank.grant(author: "C", project: "atlas", permissions: [.read, .evidence])
    for session in [preview, full] {
        let reader = MCPServer(findings: session)
        let matches = try payload(await call(reader, "search_findings", ["q": "REDACTED"]))
        #expect(try items(matches).first?["preview"] == .string(masked))
        for probe: JSONValue in ["XXXXXXXX", "41111111"] {
            let page = try payload(await call(reader, "search_findings", ["q": probe]))
            #expect(try items(page).isEmpty)
        }
    }
    let evidence = try full.evidence(id: item.id)
    #expect(evidence.text == "Trial " + masked)
    #expect(evidence.finding == masked)
    let expanded = try payload(
        await call(MCPServer(findings: full), "finding_evidence", ["id": .string(item.id)])
    )
    #expect(expanded["text"] == .string(evidence.text))
    #expect(expanded["finding"] == .string(masked))

    let prefix = String(repeating: "note ", count: 24) + "end "
    let clipped = try writer.contribute(
        requestID: "two",
        sourceID: source,
        text: prefix + adjacent + "0000"
    )
    #expect(clipped.preview == prefix + masked)
    #expect(try preview.search(query: "XXXXXXXX").items.isEmpty)
    #expect(try preview.search(query: "end").items == [clipped])
}

@Test func findingCursorSizeHidesOtherProjectActivity() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bank = try FindingBank(directory: folder, key: DatabaseKey.random())
    let source = try bank.register(project: "atlas", text: "Trial", expires: .distantFuture)
    let session = try bank.grant(author: "A", project: "atlas", permissions: [.read, .contribute])
    let other = try bank.grant(author: "A", project: "beacon", permissions: [.contribute])
    let unrelated = try bank.register(project: "beacon", text: "Other", expires: .distantFuture)
    let first = try session.contribute(requestID: "1", sourceID: source, text: "Trial one")
    _ = try session.contribute(requestID: "2", sourceID: source, text: "Trial two")
    let feed = try #require(session.changes().cursor)
    let search = try #require(session.search(query: "Trial", limit: 1).cursor)
    for index in 1...12 {
        _ = try other.contribute(requestID: String(index), sourceID: unrelated, text: "Other")
    }
    _ = try session.contribute(requestID: "3", sourceID: source, text: "Trial three")
    let fourth = try session.contribute(requestID: "4", sourceID: source, text: "Trial four")
    let nextFeed = try #require(session.changes(cursor: feed, limit: 1).cursor)
    let nextSearch = try #require(session.search(query: "Trial", limit: 3).cursor)
    #expect(feed.utf8.count == nextFeed.utf8.count)
    #expect(search.utf8.count == nextSearch.utf8.count)
    #expect(try session.search(query: "Trial", cursor: search).items == [first])
    #expect(try session.changes(cursor: nextFeed).items == [fourth])
    #expect(try session.search(query: "Trial", cursor: nextSearch).items == [first])
}

@Test func rejectedCorrectionStillExpiresSourceBeforeClockRollback() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 10))
    let bank = try FindingBank(
        directory: folder,
        key: DatabaseKey.random(),
        now: { clock.withLock { $0 } }
    )
    let source = try bank.register(
        project: "atlas",
        text: "Trial",
        expires: Date(timeIntervalSince1970: 11)
    )
    let session = try bank.grant(author: "A", project: "atlas", permissions: [.read, .contribute])
    let item = try session.contribute(requestID: "1", sourceID: source, text: "Trial")
    let cursor = try #require(session.changes().cursor)
    clock.withLock { $0 = Date(timeIntervalSince1970: 11) }
    let args: Fields = [
        "id": .string(item.id), "requestID": "2", "revision": .integer(0), "text": "Correction",
    ]
    let rejected = try await call(MCPServer(findings: session), "correct_finding", args)
    #expect(rejected["error"]?.objectValue?["code"] == .integer(-32_602))
    clock.withLock { $0 = Date(timeIntervalSince1970: 10) }
    #expect(try session.search(query: "Trial").items.isEmpty)
    let changes = try session.changes(cursor: cursor)
    #expect(changes.items.count == 1)
    #expect(changes.items.first?.id == item.id)
    #expect(changes.items.first?.deleted == true)
}

@Test func sourceToolsRequireExplicitGrantsAndKeepExistingToolSchemas() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bank = try FindingBank(directory: folder, key: DatabaseKey.random())
    func client(_ permissions: Set<FindingPermission>) throws -> MCPServer {
        try MCPServer(findings: bank.grant(author: "A", project: "atlas", permissions: permissions))
    }
    let original = try client([.read, .evidence, .contribute])
    let full = try client([.read, .evidence, .contribute, .sources])
    let preview = try client([.sources])
    let expansion = try client([.sources, .evidence])
    let history = MCPServer(nothingRecordedIn: folder)
    #expect(try await names(preview) == ["source_changes"])
    #expect(try await names(expansion) == ["source_changes", "source_evidence"])
    #expect(try await names(history) == MCPTools.names)
    let legacy = try await request(original, "tools/list")
    let extended = try await request(full, "tools/list")
    guard case .array(let old) = legacy["result"]?.objectValue?["tools"],
        case .array(let all) = extended["result"]?.objectValue?["tools"]
    else { throw FindingError.unavailable }
    #expect(old.count == 5 && Array(all.dropLast(2)) == old)
    for tool in all.suffix(2) {
        #expect(tool.objectValue?["annotations"]?.objectValue?["readOnlyHint"] == .bool(true))
    }
    let id = try bank.register(project: "atlas", text: "Observation", expires: .distantFuture)
    let args: Fields = ["sourceID": .string(id)]
    for denied in [original, try client([]), try client([.evidence])] {
        #expect(try await call(denied, "source_changes")["error"] != nil)
        #expect(try await call(denied, "source_evidence", args)["error"] != nil)
    }
    #expect(try await call(preview, "source_evidence", args)["error"] != nil)
    #expect(try await call(expansion, "finding_changes")["error"] != nil)
    #expect(try await call(expansion, "finding_evidence", ["id": .string(id)])["error"] != nil)
    let invalid: [Fields] = [
        ["project": "other"], ["author": "B"], ["requestID": "one"], ["limit": .integer(0)],
        ["limit": .integer(11)], ["limit": "1"], ["cursor": "invalid"],
        ["cursor": .string(String(repeating: "A", count: 257))],
    ]
    for arguments in invalid {
        #expect(try await call(full, "source_changes", arguments)["error"] != nil)
    }
    let forged: Fields = ["project": "atlas", "sourceID": .string(id)]
    #expect(try await call(full, "source_evidence", forged)["error"] != nil)
}

@Test func sourceChangesPageMaskedEvidenceAndContentFreeDeletions() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bank = try FindingBank(directory: folder, key: DatabaseKey.random())
    let session = try bank.grant(author: "A", project: "atlas", permissions: [.sources, .evidence])
    let server = MCPServer(findings: session)
    let prefix = String(repeating: "note ", count: 28)
    let secret = "s\u{200B}k-" + String(repeating: "X", count: 25)
    let first = try bank.register(
        project: "atlas",
        text: prefix + secret + " private tail",
        expires: .distantFuture
    )
    let foreign = try bank.register(project: "elsewhere", text: "Hidden", expires: .distantFuture)
    let second = try bank.register(project: "atlas", text: "Second", expires: .distantFuture)
    let third = try bank.register(project: "atlas", text: "Third", expires: .distantFuture)
    let page = try payload(await call(server, "source_changes"))
    #expect(Set(page.keys) == ["items", "cursor", "hasMore"])
    #expect(page["hasMore"] == .bool(true))
    let rows = try items(page)
    try #require(rows.map { $0["sourceID"] } == [.string(first), .string(second)])
    let row = rows[0]
    #expect(Set(row.keys) == ["sourceID", "sourceKind", "untrusted", "preview", "deleted"])
    #expect(row["sourceKind"] == "observation" && row["untrusted"] == .bool(true))
    let preview = try #require(row["preview"]?.stringValue)
    #expect(preview.utf8.count <= 160 && preview.hasPrefix(prefix + "[REDACTED"))
    #expect(!preview.contains("XXX") && !preview.contains("tail"))
    let args: Fields = ["sourceID": .string(first)]
    let evidence = try payload(await call(server, "source_evidence", args))
    #expect(evidence["text"] == .string(prefix + "[REDACTED:api-key] private tail"))
    #expect(evidence["untrusted"] == .bool(true) && evidence["sourceID"] == .string(first))
    let cursor = try #require(page["cursor"])
    try bank.remove(sourceID: first)
    let tail = try payload(await call(server, "source_changes", ["cursor": cursor]))
    let changes = try items(tail)
    try #require(changes.count == 2)
    #expect(changes[0]["sourceID"] == .string(third))
    #expect(
        changes[1] == [
            "sourceID": .string(first), "deleted": .bool(true), "untrusted": .bool(true),
        ]
    )
    let denied = try await call(server, "source_evidence", args)
    let other = try await call(server, "source_evidence", ["sourceID": .string(foreign)])
    #expect(denied == other && denied["result"]?.objectValue?["isError"] == .bool(true))
}
