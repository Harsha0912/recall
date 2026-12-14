import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

private typealias Connector = LocalScreenConnector

private let day = Date(timeIntervalSince1970: 1_800_000_000)
private let app = "fixture.notebook"

private func note(
    _ text: String,
    second: Int = 1,
    bundle: String = app,
    title: String = "Hidden title",
    url: String? = nil
) -> Moment {
    Moment(
        timestamp: day.addingTimeInterval(Double(second)),
        appName: "Hidden app",
        bundleID: bundle,
        windowTitle: title,
        url: url,
        text: text,
        source: .accessibility
    )
}

private actor Policy {
    var value: ExclusionList? = .defaults
    private var change: (@Sendable () async throws -> Void)?
    func set(_ next: ExclusionList?) { value = next }
    func intercept(_ action: @escaping @Sendable () async throws -> Void) { change = action }
    func read() async -> ExclusionList? {
        let action = change
        change = nil
        do { try await action?() } catch {
            Issue.record("Synthetic policy intervention failed")
            return nil
        }
        return value
    }
}

private struct Client: Sendable {
    let endpoint: Connector.Endpoint
    let grant: Connector.Grant?

    init(connector: Connector, account: UUID, grant: Connector.Grant?) {
        self.endpoint = connector.endpoint(account: account, grant: grant)
        self.grant = grant
    }

    func request(_ method: String, _ params: [String: JSONValue] = [:], id: Int = 1) async throws
        -> JSONValue
    {
        let data = try ServerJSON.encoder.encode(
            JSONValue.object([
                "jsonrpc": "2.0", "method": .string(method), "params": .object(params),
                "id": .integer(id),
            ])
        )
        let bytes = try #require(await endpoint.handle(data))
        try #require(bytes.count <= 1024)
        let reply = try JSONDecoder().decode(JSONValue.self, from: bytes)
        let fields = try #require(reply.objectValue)
        try #require(fields["jsonrpc"] == "2.0")
        if fields["error"] != nil {
            try #require(fields["result"] == nil)
            try #require(
                fields["error"] == .object(["code": .integer(-32000), "message": "Unavailable."])
            )
            return .null
        }
        try #require(fields["id"] == .integer(id))
        return try #require(fields["result"])
    }

    func initialize() async throws {
        let result = try await request(
            "initialize",
            [
                "protocolVersion": "2025-11-25", "capabilities": .object([:]),
                "clientInfo": .object(["name": "fixture", "version": "1"]),
            ]
        )
        try #require(result.objectValue?["protocolVersion"] == "2025-11-25")
        try #require(result.objectValue?["capabilities"] == .object(["tools": .object([:])]))
        try #require(try await request("tools/list") == .null)
        let ready = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        let answer = await endpoint.handle(ready)
        try #require(answer == nil)
        try #require(try await call() == .null)
        let list = try await request("tools/list", id: 2)
        guard case .array(let tools) = list.objectValue?["tools"] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try #require(tools.count == 1 && tools.first?.objectValue?["name"] == "search")
    }

    func verifySource(_ text: String) async throws {
        let time = ISO8601DateFormatter().string(from: day.addingTimeInterval(1))
        let expected = JSONValue.array([
            .object([
                "kind": "screen", "startedAt": .string(time), "snippet": .string(text),
            ])
        ])
        let actual = try await call()
        try #require(actual == expected)
    }

    func call(_ query: String = "Marigold", id: Int = 3) async throws -> JSONValue {
        let result = try await request(
            "tools/call",
            ["name": "search", "arguments": .object(["q": .string(query)])],
            id: id
        )
        if result == .null { return .null }
        let body = try #require(result.objectValue?["structuredContent"])
        let text = String(decoding: try ServerJSON.encoder.encode(body), as: UTF8.self)
        try #require(
            result
                == .object([
                    "structuredContent": body,
                    "content": .array([.object(["type": "text", "text": .string(text)])]),
                ])
        )
        try #require(body.objectValue?["mode"] == "keyword")
        return try #require(body.objectValue?["results"])
    }
}

private func trial(_ body: (Connector, UUID, MomentStore, Policy) async throws -> Void) async throws
{
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
        at: root,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    defer {
        do { try FileManager.default.removeItem(at: root) } catch {
            Issue.record("Could not remove synthetic connector fixture")
        }
    }
    let db = try RecallDatabase(
        databaseURL: root.appendingPathComponent("fixture.db"),
        keyStore: InMemoryKeyStore()
    )
    let account = UUID()
    let policy = Policy()
    let connector = Connector(
        account: account,
        store: db.moments,
        exclusions: { await policy.read() }
    )
    try await body(connector, account, db.moments, policy)
}

@MainActor
private func approved(_ host: Connector, _ account: UUID) throws -> GrokConnectorSetup.Review {
    let setup = GrokConnectorSetup(authority: host.authority)
    setup.setOnline(true)
    let review = try #require(setup.beginReview(.init(account: account, bundle: app, since: day)))
    try #require(setup.approve(review) != nil)
    return review
}

private func openClient(_ connector: Connector, _ account: UUID) async throws -> Client {
    await connector.setOnline(true)
    let review = try await approved(connector, account)
    let grant = try #require(await connector.enable(review))
    let client = Client(connector: connector, account: account, grant: grant)
    try await client.initialize()
    return client
}

@Suite(.serialized) struct LocalScreenConnectorTests {
    @Test func grokTracingIsOptionalAndGrantsNoAccess() async throws {
        try await trial { connector, account, store, _ in
            try store.insert(note("Marigold agenda"))
            let client = try await openClient(connector, account)
            let conversation = String(repeating: "c", count: 64)
            let trace: [String: JSONValue] = [
                "gen_ai.conversation.id": .string(conversation),
                "gen_ai.tool.call.id": "fixture-call-1",
            ]
            var params: [String: JSONValue] = [
                "name": "search", "arguments": .object(["q": "Marigold"]),
            ]
            let reference = try await client.request("tools/call", params)
            try #require(reference.objectValue?["structuredContent"] != nil)
            params["_meta"] = .object(trace)
            let traced = try await client.request("tools/call", params)
            #expect(traced == reference)
            let alternate = Client(connector: connector, account: UUID(), grant: client.grant)
            let none = Client(connector: connector, account: account, grant: nil)
            #expect(try await alternate.request("tools/call", params) == .null)
            #expect(try await none.request("tools/call", params) == .null)
            let original = params
            for value: JSONValue in [
                .string(conversation),
                .object(["gen_ai.tool.call.id": .integer(8)]),
                .object(["gen_ai.conversation.id": "short", "gen_ai.tool.call.id": "one"]),
                .object(trace.merging(["context": "privateOwner"]) { _, next in next }),
                .object(trace.merging(["gen_ai.tool.call.id": ""]) { _, next in next }),
                .object(trace.merging(["gen_ai.tool.call.id": "one\ntwo"]) { _, next in next }),
            ] {
                params["_meta"] = value
                #expect(try await client.request("tools/call", params) == .null)
            }
            params = original
            params["arguments"] = .object(["q": "Marigold", "account": "unknown"])
            #expect(try await client.request("tools/call", params) == .null)
            params = original
            params["account"] = .string(account.uuidString)
            #expect(try await client.request("tools/call", params) == .null)
            let grant = try #require(client.grant)
            _ = await connector.revoke(grant.review)
            #expect(try await client.request("tools/call", original) == .null)
        }
    }

    @Test func boundedScreenProjection() async throws {
        try await trial { connector, account, store, policy in
            for row in [
                note("Marigold itinerary\nUnrelated line"),
                note("Marigold private", title: "Incognito"),
                note("Marigold other", bundle: "fixture.other"),
                note("Marigold before", second: -1),
                note("Marigold after", second: 86400),
                note("Marigold site", url: "https://blocked.invalid/"),
                note("Other", title: "Marigold"),
                note("Marigold " + String(repeating: "é", count: 80)),
            ] { try store.insert(row) }
            let client = try await openClient(connector, account)
            try await client.verifySource("Marigold itinerary")
            var blocked = ExclusionList.defaults
            blocked.bundleIDs.insert(app)
            await policy.set(blocked)
            #expect(try await client.call() == .array([]))
            await policy.set(nil)
            #expect(try await client.call() == .null)
        }
    }

    @Test func authenticationAndLifecycle() async throws {
        try await trial { connector, account, store, _ in
            try store.insert(note("Marigold itinerary"))
            let anonymous = Client(connector: connector, account: account, grant: nil)
            let pending = try await approved(connector, account)
            #expect(await connector.enable(pending) == nil)
            await connector.setOnline(true)
            #expect(await connector.enable(pending) == nil)
            #expect(try await anonymous.request("tools/list") == .null)
            let setup = await GrokConnectorSetup(authority: connector.authority)
            await setup.setOnline(true)
            #expect(
                await setup.beginReview(
                    .init(account: account, bundle: "com.apple.Safari", since: day)
                ) == nil
            )
            let client = try await openClient(connector, account)
            try await client.verifySource("Marigold itinerary")
            let foreign = Client(connector: connector, account: UUID(), grant: client.grant)
            #expect(try await foreign.call() == .null)
            #expect(try await anonymous.call() == .null)
            let second = Connector(account: account, store: store, exclusions: { .defaults })
            _ = try await openClient(second, account)
            let replay = Client(connector: second, account: account, grant: client.grant)
            #expect(try await replay.call() == .null)
            await connector.setOnline(false)
            #expect(try await client.call() == .null)
            await connector.setOnline(true)
            #expect(try await client.call() == .null)
            let restored = try await openClient(connector, account)
            try await restored.verifySource("Marigold itinerary")
            let restoredGrant = try #require(restored.grant)
            await connector.revoke(restoredGrant.review)
            #expect(try await restored.call() == .null)
        }
    }

    @Test func changesBeforeRelease() async throws {
        try await trial { connector, account, store, policy in
            let original = note("Marigold itinerary")
            try store.insert(original)
            let client = try await openClient(connector, account)
            try await client.verifySource("Marigold itinerary")
            await policy.intercept {
                var changed = original
                changed.text = "Changed"
                try store.update(changed)
            }
            #expect(try await client.call() == .array([]))
            try store.update(original)
            await policy.intercept {
                let count = try store.delete(from: day, to: day.addingTimeInterval(2))
                try #require(count == 1)
            }
            #expect(try await client.call() == .array([]))
            #expect(try await client.call() == .array([]))
            try store.insert(note("Marigold new"))
            await policy.intercept {
                let review = try await approved(connector, account)
                let renewed = await connector.enable(review)
                try #require(renewed != nil)
            }
            #expect(try await client.call() == .null)
            let replacement = try await openClient(connector, account)
            try await replacement.verifySource("Marigold new")
            #expect(try await client.call() == .null)
            let current = try #require(replacement.grant)
            await policy.intercept { await connector.revoke(current.review) }
            #expect(try await replacement.call() == .null)
            #expect(try await client.call() == .null)
        }
    }

    @Test func cancellationAndConcurrentQuota() async throws {
        try await trial { connector, account, store, policy in
            try store.insert(note("Marigold itinerary"))
            let client = try await openClient(connector, account)
            await policy.intercept {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            let cancelled = Task { try await client.call() }
            let result = try await cancelled.value
            try #require(cancelled.isCancelled && result == .null)
            let accepted = try await withThrowingTaskGroup(of: Int.self) { group in
                for id in 10..<22 {
                    group.addTask {
                        let answer = try await client.call(id: id)
                        if answer == .null { return 0 }
                        guard case .array(let rows) = answer, rows.count == 1 else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        return 1
                    }
                }
                var total = 0
                for try await count in group { total += count }
                return total
            }
            #expect(accepted == 9)
        }
    }

    @Test func rejectsBroadRequestsAndBoundsAnswers() async throws {
        try await trial { connector, account, store, _ in
            let client = try await openClient(connector, account)
            for name in ["control", "get_timeline", "get_current_context", "get_transcript"] {
                #expect(
                    try await client.request(
                        "tools/call",
                        ["name": .string(name), "arguments": .object([:])]
                    ) == .null
                )
            }
            #expect(
                try await client.request(
                    "tools/call",
                    [
                        "name": "search",
                        "arguments": .object(["q": "Marigold", "limit": .integer(99)]),
                    ]
                ) == .null
            )
            for query in [
                "", "a", "Marigold*", String(repeating: "a", count: 81),
                String(repeating: "a", count: 2049),
            ] {
                #expect(try await client.call(query) == .null)
            }
            try store.insert(note("Marker 4242.4242.4242.4242"))
            let masked = try await client.call("Marker")
            let time = ISO8601DateFormatter().string(from: day.addingTimeInterval(1))
            #expect(
                masked
                    == .array([
                        .object([
                            "kind": "screen", "startedAt": .string(time),
                            "snippet": "Marker [REDACTED:card]",
                        ])
                    ])
            )
            for index in 1...4 {
                try store.insert(note("Marigold compact", second: index))
                try store.insert(note("Large " + String(repeating: "x", count: 150), second: index))
            }
            let answer = try await client.call()
            guard case .array(let hits) = answer else { throw CocoaError(.fileReadCorruptFile) }
            #expect(hits.count == 3)
            #expect(try await client.call("Large") == .null)
            for _ in 0..<7 { #expect(try await client.call("Missing") == .array([])) }
            #expect(try await client.call("Missing") == .null)
        }
    }
}
