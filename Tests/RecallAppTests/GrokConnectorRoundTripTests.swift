import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallServer

private actor RoundTripPolicy {
    private var onRead: (@Sendable () async -> Void)?

    func intercept(_ action: @escaping @Sendable () async -> Void) {
        onRead = action
    }

    func read() async -> ExclusionList {
        let action = onRead
        onRead = nil
        await action?()
        var exclusions = ExclusionList.defaults
        exclusions.privateWindowMarkers.append("Restricted fixture")
        return exclusions
    }
}

@MainActor
private struct ScreenTrial {
    typealias Setup = GrokConnectorSetup
    typealias Host = LocalScreenConnector

    let setup: Setup
    let host: Host
    let scope: Setup.Scope
    let store: MomentStore

    @MainActor
    struct Session {
        let review: Setup.Review
        let grant: Host.Grant
        let endpoint: Host.Endpoint

        func request(_ method: String, params: [String: JSONValue] = [:], id: Int) async throws
            -> JSONValue?
        {
            let message = JSONValue.object([
                "jsonrpc": "2.0", "method": .string(method), "id": .integer(id),
                "params": .object(params),
            ])
            let data = try ServerJSON.encoder.encode(message)
            let reply = try #require(await endpoint.handle(data))
            try #require(reply.count <= 1024)
            let fields = try #require(
                try JSONDecoder().decode(JSONValue.self, from: reply).objectValue
            )
            try #require(fields["jsonrpc"] == "2.0")
            if let error = fields["error"] {
                try #require(
                    error == .object(["code": .integer(-32000), "message": "Unavailable."])
                )
                try #require(fields["result"] == nil)
                return nil
            }
            try #require(fields["id"] == .integer(id))
            let value = try #require(fields["result"])
            return value
        }

        func search(_ query: String, id: Int) async throws -> [Setup.Hit]? {
            guard
                let reply = try await request(
                    "tools/call",
                    params: ["name": "search", "arguments": .object(["q": .string(query)])],
                    id: id
                )
            else { return nil }
            let body = try #require(reply.objectValue?["structuredContent"])
            let text = String(decoding: try ServerJSON.encoder.encode(body), as: UTF8.self)
            try #require(
                reply.objectValue?["content"]
                    == .array([.object(["type": "text", "text": .string(text)])])
            )
            guard case .array(let rows) = body.objectValue?["results"], rows.count <= 3 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return try rows.map { row in
                let fields = try #require(row.objectValue)
                let snippet = try #require(fields["snippet"]?.stringValue)
                let stamp = try #require(fields["startedAt"]?.stringValue)
                let date = try #require(ISO8601DateFormatter().date(from: stamp))
                try #require(fields.count == 3 && snippet.utf8.count <= 160)
                return Setup.Hit(
                    kind: try #require(fields["kind"]?.stringValue),
                    startedAt: date,
                    snippet: snippet
                )
            }
        }
    }

    func insert(_ text: String, second: Int, title: String = "Notebook") throws {
        try store.insert(
            Moment(
                timestamp: scope.since.addingTimeInterval(Double(second)),
                appName: "Fixture",
                bundleID: scope.bundle,
                windowTitle: title,
                text: text,
                source: .accessibility
            )
        )
    }

    func connect(challenge: UUID, second: Int) async throws -> Session {
        let review = try #require(setup.beginReview(scope))
        try #require(review.scope == scope)
        for detail in [
            "fixture.notebook", "read-only", "retain", "ten", "five minutes", "160 bytes",
            "No audio",
        ] {
            try #require(review.disclosure.contains(detail))
        }
        let approved = try #require(setup.approve(review))
        let grant = try #require(await host.enable(review))
        let session = Session(
            review: review,
            grant: grant,
            endpoint: host.endpoint(account: approved.account, grant: grant)
        )
        let at = approved.since.addingTimeInterval(Double(second))
        let query = challenge.uuidString.replacingOccurrences(of: "-", with: " ")
        try insert(query, second: second)
        setup.provisioned(review, scope: approved, grant: grant, challenge: challenge, at: at)
        try #require(setup.status == .configured)
        let result = try await session.request(
            "initialize",
            params: [
                "protocolVersion": "2025-11-25", "capabilities": .object([:]),
                "clientInfo": .object(["name": "fixture", "version": "1"]),
            ],
            id: 1
        )
        try #require(result?.objectValue?["protocolVersion"] == "2025-11-25")
        let notification = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        let ack = await session.endpoint.handle(notification)
        try #require(ack == nil)
        setup.observe(.initializedSession, for: review, account: approved.account, grant: grant)
        let list = try await session.request("tools/list", id: 2)
        guard case .array(let tools) = list?.objectValue?["tools"] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let names = try tools.map { tool in try #require(tool.objectValue?["name"]?.stringValue) }
        setup.observe(.listed(names), for: review, account: approved.account, grant: grant)
        try #require(setup.status == .configured)
        let hits = try #require(try await session.search(query, id: 3))
        setup.observe(.search(hits), for: review, account: approved.account, grant: grant)
        try #require(setup.status == .connected)
        return session
    }
}

@MainActor
struct GrokConnectorRoundTripTests {
    @Test func approvedSearchRequiresFreshProofAfterDisconnect() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer {
            do { try FileManager.default.removeItem(at: root) } catch {
                Issue.record("Fixture cleanup failed")
            }
        }
        let store = try RecallDatabase(
            databaseURL: root.appendingPathComponent("test.db"),
            keyStore: InMemoryKeyStore()
        ).moments
        let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let scope = GrokConnectorSetup.Scope(
            account: UUID(),
            bundle: "fixture.notebook",
            since: start
        )
        let policy = RoundTripPolicy()
        let host = LocalScreenConnector(
            account: scope.account,
            store: store,
            now: { clock.withLock { $0 } },
            exclusions: { await policy.read() }
        )
        let setup = GrokConnectorSetup(authority: host.authority)
        let trial = ScreenTrial(setup: setup, host: host, scope: scope, store: store)
        try #require(setup.status == .off)
        await host.setOnline(true)
        setup.setOnline(true)
        try #require(
            setup.beginReview(.init(account: scope.account, bundle: "fixture.other", since: start))
                == nil
        )
        let first = try await trial.connect(
            challenge: #require(UUID(uuidString: "ABCDABCD-AAAA-4BBB-8CCC-DDDDDDDDDDD1")),
            second: 1
        )
        try trial.insert("Marigold agenda", second: 2)
        try trial.insert("Marigold hidden", second: 3, title: "Restricted fixture")
        try trial.insert("Marigold " + String(repeating: "x", count: 161), second: 4)
        let expected = GrokConnectorSetup.Hit(
            kind: "screen",
            startedAt: start.addingTimeInterval(2),
            snippet: "Marigold agenda"
        )
        try #require(try await first.search("Marigold", id: 4) == [expected])
        try #require(
            try store.delete(from: start.addingTimeInterval(2), to: start.addingTimeInterval(3))
                == 1
        )
        try #require(try await first.search("Marigold", id: 5) == [])
        await host.setOnline(false)
        setup.setOnline(false)
        try #require(setup.status == .offline)
        try #require(try await first.search("Marigold", id: 6) == nil)
        await host.setOnline(true)
        setup.setOnline(true)
        try #require(setup.beginReview(scope) == nil)
        setup.revoked(await host.revoke(first.review))
        let second = try await trial.connect(
            challenge: #require(UUID(uuidString: "ABCDABCD-AAAA-4BBB-8CCC-DDDDDDDDDDD5")),
            second: 5
        )
        try #require(try await first.search("Marigold", id: 7) == nil)
        clock.withLock { $0 += .seconds(300) }
        try #require(setup.status == .unverified)
        try #require(try await second.search("Marigold", id: 4) == nil)
        let expired = try #require(setup.disconnect())
        setup.revoked(await host.revoke(expired))
        let third = try await trial.connect(
            challenge: #require(UUID(uuidString: "ABCDABCD-AAAA-4BBB-8CCC-DDDDDDDDDDD6")),
            second: 6
        )
        try trial.insert("Marigold new", second: 7)
        await policy.intercept {
            await MainActor.run { _ = setup.disconnect() }
        }
        try #require(try await third.search("Marigold", id: 4) == nil)
        try #require(setup.status == .revoking)
        try #require(try await third.search("Marigold", id: 5) == nil)
        setup.revoked(await host.revoke(third.review))
        try #require(setup.status == .off)

        let retained = try await trial.connect(challenge: UUID(), second: 8)
        let alternate = GrokConnectorSetup(authority: host.authority)
        alternate.setOnline(true)
        let replacement = ScreenTrial(setup: alternate, host: host, scope: scope, store: store)
        let latest = try await replacement.connect(challenge: UUID(), second: 9)
        try #require(setup.status == .unverified)
        try #require(try await retained.search("Marigold", id: 4) == nil)
        try #require(await host.enable(retained.review) == nil)
        try #require(await host.enable(latest.review) == nil)
        setup.revoked(await host.revoke(retained.review))
        try #require(setup.status == .off)
        #expect(setup.status.guidance.contains("Other connections may still have access"))
        try #require(alternate.status == .connected)
        let rows = try #require(try await latest.search("Marigold", id: 4))
        try #require(rows.map { $0.snippet } == ["Marigold new"])
        let receipt = await host.revoke(latest.review)
        try #require(alternate.status == .unverified)
        try #require(alternate.pendingDisclosure == latest.review.disclosure)
        try #require(try await latest.search("Marigold", id: 5) == nil)
        alternate.revoked(receipt)
        try #require(alternate.status == .off)
    }
}
