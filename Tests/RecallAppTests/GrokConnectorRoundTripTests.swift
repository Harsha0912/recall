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

extension GrokConnectorRoundTripTests {
    @Test func serviceRestartRequiresIndependentApprovalAndFreshSearch() async throws {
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
        let scope = GrokConnectorSetup.Scope(
            account: UUID(),
            bundle: "fixture.notebook",
            since: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let policy = RoundTripPolicy()
        let instant = ContinuousClock.now
        func service() -> ScreenTrial {
            let host = LocalScreenConnector(
                account: scope.account,
                store: store,
                now: { instant },
                exclusions: { await policy.read() }
            )
            return ScreenTrial(
                setup: GrokConnectorSetup(authority: host.authority),
                host: host,
                scope: scope,
                store: store
            )
        }
        let original = service()
        let retired = original.host
        await retired.setOnline(true)
        original.setup.setOnline(true)
        let old = try await original.connect(
            challenge: #require(UUID(uuidString: "ABCDEFAA-AAAA-4BBB-8CCC-DDDDDDDDDDD1")),
            second: 1
        )
        try original.insert("Marigold agenda", second: 2)
        let expected = GrokConnectorSetup.Hit(
            kind: "screen",
            startedAt: scope.since.addingTimeInterval(2),
            snippet: "Marigold agenda"
        )
        let before = try await old.search("Marigold", id: 4)
        let originalFound = before == [expected]
        try #require(originalFound)
        await policy.intercept { await retired.setOnline(false) }
        let interrupted = try await old.search("Marigold", id: 5)
        try #require(interrupted == nil)
        try #require(original.setup.status == .unverified)
        try #require(try await old.search("Marigold", id: 6) == nil)
        await retired.setOnline(true)
        try #require(await retired.enable(old.review) == nil)
        try #require(try await old.search("Marigold", id: 7) == nil)
        await retired.setOnline(false)

        let next = service()
        await next.host.setOnline(true)
        next.setup.setOnline(true)
        try #require(next.setup.status == .off)
        try #require(await next.host.enable(old.review) == nil)
        let fresh = try await next.connect(
            challenge: #require(UUID(uuidString: "ABCDEFAA-AAAA-4BBB-8CCC-DDDDDDDDDDD2")),
            second: 3
        )
        let stale = ScreenTrial.Session(
            review: old.review,
            grant: old.grant,
            endpoint: next.host.endpoint(account: scope.account, grant: old.grant)
        )
        try #require(try await stale.search("Marigold", id: 4) == nil)
        next.setup.revoked(await retired.revoke(fresh.review))
        next.setup.revoked(await next.host.revoke(old.review))
        try #require(next.setup.status == .connected)
        let after = try await fresh.search("Marigold", id: 4)
        let recovered = after == [expected]
        try #require(recovered)
        let pending = try #require(next.setup.disconnect())
        try #require(try await fresh.search("Marigold", id: 5) == nil)
        next.setup.revoked(await next.host.revoke(pending))
        try #require(next.setup.status == .off)
        try #require(await next.host.enable(pending) == nil)
    }
}

private actor SyntheticSpeechReview {
    final class Approval: Sendable {
        fileprivate init() {}
    }

    let account: UUID
    let record: TranscriptRecord
    let store: TranscriptStore
    private var active: Approval?

    init(account: UUID, record: TranscriptRecord, store: TranscriptStore) {
        self.account = account
        self.record = record
        self.store = store
    }

    func approve(account: UUID, shown: TranscriptRecord) -> Approval? {
        guard account == self.account, shown.id != nil, shown == record else { return nil }
        let approval = Approval()
        active = approval
        return approval
    }

    func revoke() { active = nil }

    func search(
        _ query: String,
        account: UUID,
        approval: Approval?,
        allowed: @Sendable () async throws -> Bool?
    ) async throws -> String? {
        guard let approval, approval === active, account == self.account else { return nil }
        let matches = try store.search(
            query,
            limit: 3,
            since: record.startedAt,
            until: record.endedAt
        )
        guard matches.contains(where: { $0.record == record }),
            try await allowed() == true, active === approval,
            try store.segments(
                startedFrom: record.startedAt,
                to: record.endedAt,
                limit: 3
            ).contains(record)
        else { return nil }
        let line = MCPTools.outgoing(record.text)
        guard line.utf8.count <= 160, line.localizedCaseInsensitiveContains(query) else {
            return nil
        }
        return line
    }
}

extension GrokConnectorRoundTripTests {
    @Test func screenAndSpeechRequireSeparateReviews() async throws {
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
        let db = try RecallDatabase(
            databaseURL: root.appendingPathComponent("test.db"),
            keyStore: InMemoryKeyStore()
        )
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let scope = GrokConnectorSetup.Scope(
            account: UUID(),
            bundle: "fixture.notebook",
            since: start
        )
        let policy = RoundTripPolicy()
        let host = LocalScreenConnector(
            account: scope.account,
            store: db.moments,
            exclusions: { await policy.read() }
        )
        let setup = GrokConnectorSetup(authority: host.authority)
        let trial = ScreenTrial(setup: setup, host: host, scope: scope, store: db.moments)
        await host.setOnline(true)
        setup.setOnline(true)
        let session = try await trial.connect(
            challenge: #require(UUID(uuidString: "ABCDEFAA-AAAA-4BBB-8CCC-DDDDDDDDDDD3")),
            second: 1
        )
        try trial.insert("Marigold agenda", second: 2)
        try trial.insert("Marigold private", second: 3, title: "Restricted fixture")
        let at = start.addingTimeInterval(2)
        let end = at.addingTimeInterval(1)
        let selected = try db.transcripts.insert(
            TranscriptRecord(
                stream: .system,
                startedAt: at,
                endedAt: end,
                text: "Marigold spoken 4242.4242.4242.4242"
            )
        )
        let excluded = try db.transcripts.insert(
            TranscriptRecord(stream: .mic, startedAt: at, endedAt: end, text: "Marigold private")
        )
        let speech = SyntheticSpeechReview(
            account: scope.account,
            record: selected,
            store: db.transcripts
        )
        let query = "Marigold"
        let account = scope.account
        let wrong = UUID()
        let visible = try await session.search(query, id: 4)
        let screenOnly =
            visible == [.init(kind: "screen", startedAt: at, snippet: "Marigold agenda")]
        try #require(screenOnly)
        try #require(
            try await speech.search(query, account: account, approval: nil) { true } == nil
        )
        try #require(await speech.approve(account: wrong, shown: selected) == nil)
        try #require(await speech.approve(account: account, shown: excluded) == nil)
        let first = try #require(await speech.approve(account: account, shown: selected))
        try #require(
            try await speech.search(query, account: wrong, approval: first) { true } == nil
        )
        try #require(
            try await speech.search(query, account: account, approval: first) { nil } == nil
        )
        try #require(
            try await speech.search(query, account: account, approval: first) { false } == nil
        )
        let interrupted = try await speech.search(query, account: account, approval: first) {
            await speech.revoke()
            return true
        }
        try #require(interrupted == nil)
        let fresh = try #require(await speech.approve(account: account, shown: selected))
        try #require(
            try await speech.search(query, account: account, approval: first) { true } == nil
        )
        try #require(try db.moments.delete(from: at, to: end) == 1)
        try #require(try await session.search(query, id: 5) == [])
        let privateOnly = try await speech.search("private", account: account, approval: fresh) {
            true
        }
        try #require(privateOnly == nil)
        let spoken = try await speech.search(query, account: account, approval: fresh) { true }
        let masked = spoken == "Marigold spoken [REDACTED:card]"
        try #require(masked)
        let deleted = try await speech.search(query, account: account, approval: fresh) {
            let removed = try db.transcripts.delete(from: at, to: end)
            try #require(removed == 2)
            return true
        }
        try #require(deleted == nil)
        try #require(try db.transcripts.search(query).isEmpty)
        let gone = try await speech.search(query, account: account, approval: fresh) { true }
        try #require(gone == nil)
        try trial.insert("Marigold restored screen", second: 4)
        let retained = try await session.search(query, id: 6)
        let independent = retained?.map { $0.snippet } == ["Marigold restored screen"]
        try #require(independent)
        await speech.revoke()
        setup.revoked(await host.revoke(session.review))
        try #require(setup.status == .off)
    }
}
