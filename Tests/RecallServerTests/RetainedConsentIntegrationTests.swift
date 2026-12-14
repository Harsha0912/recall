import Foundation
import RecallStorage
import Testing

@testable import RecallCore
@testable import RecallServer

private typealias Binding = RemoteSearchBinding
private typealias Search = RetainedSearch

@MainActor
private final class SyntheticBinding: ProtectedSearchApprovals, RemoteSearchVerifier {
    let selected = Binding(
        account: UUID(),
        client: UUID(),
        resource: UUID(),
        audience: .bot(UUID()),
        scope: .onDemandRetainedScreenTextAndTranscriptSearch,
        policyRevision: UUID(),
        context: .privateOwner
    )
    var caller: Binding?
    var proof: UUID?
    var exclusions = ExclusionList.defaults
    var onRead: (@MainActor () async throws -> Void)?
    private var session: UUID?
    private var sealed: Binding?
    private(set) var reads = 0

    func claimSession(_ id: UUID) throws -> Binding? {
        session = id
        defer { sealed = nil }
        return sealed
    }

    func isCurrent(_ id: UUID) throws -> Bool { id == session }

    func sealForCleanRestart(_ binding: Binding, session id: UUID) throws {
        guard id == session else { throw RemoteSearchConsent.Failure.denied }
        sealed = binding
    }

    func invalidateCurrentDurablyOrLock() -> UUID? {
        defer {
            session = nil
            sealed = nil
        }
        return session
    }

    func invalidateDurablyOrLock(_ id: UUID) {
        if session == id { _ = invalidateCurrentDurablyOrLock() }
    }

    func eraseInvalidated(_ id: UUID) throws {}

    func authenticatedCaller() throws -> Binding {
        guard let caller else { throw RemoteSearchConsent.Failure.denied }
        return caller
    }

    func authenticatedBinding() throws -> Binding { selected }

    func verifiedSyntheticProof(for binding: Binding, challenge: UUID) throws -> Bool {
        binding == selected && challenge == proof
    }

    func policy() async -> ExclusionList? {
        reads += 1
        let change = onRead
        onRead = nil
        do { try await change?() } catch {
            Issue.record("Synthetic transition failed")
            return nil
        }
        return exclusions
    }
}

@MainActor
private final class DeliverySink {
    private let change: @MainActor () throws -> Void
    private(set) var chosen = 0
    var received: Data?

    init(_ change: @escaping @MainActor () throws -> Void) {
        self.change = change
    }

    func waitForCapacity(_ count: Int) async -> Bool {
        chosen = count
        do {
            try change()
            return true
        } catch {
            Issue.record("Transition failed")
            return false
        }
    }
}

@MainActor
private final class LocalSearchTrial {
    let consent: RemoteSearchConsent
    private let lab: SyntheticBinding
    private let selected: Binding
    private let search: Search
    private var local: Search.Approval?

    init(
        _ lab: SyntheticBinding,
        db: RecallDatabase,
        origins: @escaping @Sendable () -> [Search.Origin]
    ) {
        self.lab = lab
        selected = lab.selected
        consent = RemoteSearchConsent(store: lab, verifier: lab, selection: lab.selected)
        search = Search(
            database: db,
            peer: .init(account: lab.selected.account, client: lab.selected.client),
            policy: { await lab.policy() },
            verifiedOrigins: origins
        )
    }

    func reviewLocally(_ scope: Search.Scope) async throws -> Search.Review {
        try consent.requireConsent()
        guard scope.peer.account == selected.account, scope.peer.client == selected.client else {
            throw RemoteSearchConsent.Failure.denied
        }
        local = nil
        await search.setOnline(true)
        let review = try #require(await search.review(scope))
        try consent.requireConsent()
        return review
    }

    func acceptLocally(_ review: Search.Review) async throws {
        try consent.requireConsent()
        let approved = try #require(await search.approve(review))
        try consent.requireConsent()
        local = approved
    }

    func restart() async throws {
        local = nil
        try consent.prepareCleanRestart()
        await search.setOnline(false)
    }

    func call(_ data: Data, for scope: Search.Scope, sink: DeliverySink? = nil) async -> Data? {
        guard data.count <= 512,
            let fields = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue,
            fields.count == 4, fields["jsonrpc"] == "2.0", fields["method"] == "tools/call",
            case .integer(let id)? = fields["id"], id > 0,
            let params = fields["params"]?.objectValue, params.count == 2,
            params["name"] == "search", let args = params["arguments"]?.objectValue,
            args.count == 1, let query = args["q"]?.stringValue,
            (try? consent.requireConsent()) != nil,
            let approved = local, approved.scope == scope,
            let batch = await search.prepare(query, scope: scope, approval: approved),
            local === approved, approved.scope == scope,
            (try? consent.requireConsent()) != nil
        else { return nil }
        let hits = batch.hits
        let response = JSONValue.object([
            "jsonrpc": "2.0", "id": .integer(id),
            "result": .object([
                "structuredContent": .object([
                    "exhaustive": .bool(false), "coverage": .string(batch.coverage),
                    "results": .array(hits.map { .string($0.snippet) }),
                ])
            ]),
        ])
        guard let encoded = try? ServerJSON.encoder.encode(response), encoded.count <= 2048
        else { return nil }
        if let sink {
            guard await sink.waitForCapacity(hits.count) else { return nil }
        }
        guard await search.valid(approved), local === approved, approved.scope == scope,
            (try? consent.requireConsent()) != nil,
            batch.stillCurrent(lab.exclusions), !Task.isCancelled
        else { return nil }
        sink?.received = encoded
        return encoded
    }
}

@MainActor
struct RetainedConsentIntegrationTests {
    private func request(_ id: Int, _ query: String = "Marigold") throws -> Data {
        try ServerJSON.encoder.encode(
            JSONValue.object([
                "jsonrpc": "2.0", "id": .integer(id), "method": "tools/call",
                "params": .object(["name": "search", "arguments": .object(["q": .string(query)])]),
            ])
        )
    }

    private func matches(_ data: Data?, id: Int, snippets: [String]) throws -> Bool {
        guard let data else { return false }
        return try JSONDecoder().decode(JSONValue.self, from: data)
            == .object([
                "jsonrpc": "2.0", "id": .integer(id),
                "result": .object([
                    "structuredContent": .object([
                        "exhaustive": .bool(false),
                        "coverage": .string(
                            "Partial keyword search of verified native sources in the approved app, time and stream. "
                                + "Browser pages, OCR and speech without source proof are omitted."
                        ),
                        "results": .array(snippets.map { .string($0) }),
                    ])
                ]),
            ])
    }

    @Test func twoGatesAndRestart() async throws {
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
        let lab = SyntheticBinding()
        let binding = lab.selected
        lab.caller = binding
        let app = "fixture.notebook"
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let end = at.addingTimeInterval(1)
        let note = Moment(
            timestamp: at,
            appName: "Notebook",
            bundleID: app,
            windowTitle: "Agenda",
            text: "Marigold screen 4242.4242.4242.4242",
            source: .accessibility
        )
        try db.moments.insert(note)
        let speech = try db.transcripts.insert(
            TranscriptRecord(stream: .system, startedAt: at, endedAt: end, text: "Marigold speech")
        )
        try db.transcripts.insert(
            TranscriptRecord(stream: .system, startedAt: at, endedAt: end, text: "Marigold unknown")
        )
        func host() -> LocalSearchTrial {
            LocalSearchTrial(lab, db: db) {
                [Search.Evidence.screen(note), .speech(speech)].map {
                    .init(
                        nativeEvidence: $0,
                        bundle: app,
                        title: "Agenda",
                        url: nil,
                        isPrivate: false
                    )
                }
            }
        }
        let peer = Search.Peer(account: binding.account, client: binding.client)
        func scope(_ source: Search.Source) -> Search.Scope {
            .init(peer: peer, source: source, bundle: app, since: at, until: end)
        }
        let screen = scope(.screen)
        let system = scope(.speech(.system))
        let first = host()
        guard case .review(let displayed, let nonce) = try first.consent.start(),
            displayed == binding
        else {
            Issue.record("Expected local review")
            return
        }
        let challenge = try first.consent.approveLocally(nonce)
        let one = try request(1)
        #expect(await first.call(one, for: screen) == nil)
        lab.proof = challenge
        try first.consent.confirm(challenge)
        let local = try await first.reviewLocally(screen)
        #expect(await first.call(one, for: screen) == nil)
        try await first.acceptLocally(local)
        let visible = try matches(
            await first.call(one, for: screen),
            id: 1,
            snippets: ["Marigold screen [REDACTED:card]"]
        )
        try #require(visible)
        #expect(await first.call(one, for: system) == nil)
        #expect(await first.call(Data(repeating: 0, count: 513), for: screen) == nil)
        let before = lab.reads
        for wrong in [
            Binding(
                account: UUID(),
                client: binding.client,
                resource: binding.resource,
                audience: binding.audience,
                scope: binding.scope,
                policyRevision: binding.policyRevision,
                context: .privateOwner
            ),
            Binding(
                account: binding.account,
                client: UUID(),
                resource: binding.resource,
                audience: binding.audience,
                scope: binding.scope,
                policyRevision: binding.policyRevision,
                context: .privateOwner
            ),
            Binding(
                account: binding.account,
                client: binding.client,
                resource: binding.resource,
                audience: .account,
                scope: binding.scope,
                policyRevision: binding.policyRevision,
                context: .privateOwner
            ),
        ] {
            lab.caller = wrong
            #expect(await first.call(one, for: screen) == nil)
            lab.caller = binding
            lab.onRead = { lab.caller = wrong }
            #expect(await first.call(one, for: screen) == nil)
            lab.caller = binding
        }
        #expect(lab.reads == before + 3)
        lab.onRead = {
            let replacement = try await first.reviewLocally(system)
            try await first.acceptLocally(replacement)
        }
        #expect(await first.call(one, for: screen) == nil)
        #expect(await first.call(one, for: scope(.speech(.mic))) == nil)
        let two = try request(2)
        let known = try matches(await first.call(two, for: system), id: 2, snippets: [speech.text])
        try #require(known)
        let unknown = try matches(
            await first.call(request(3, "unknown"), for: system),
            id: 3,
            snippets: []
        )
        try #require(unknown)
        try await first.restart()
        #expect(await first.call(two, for: system) == nil)
        let next = host()
        guard case .challenge(let proof) = try next.consent.start(), proof != challenge else {
            Issue.record("Expected fresh proof")
            return
        }
        #expect(throws: RemoteSearchConsent.Failure.self) { try next.consent.requireConsent() }
        #expect(await next.call(two, for: system) == nil)
        lab.proof = proof
        try next.consent.confirm(proof)
        #expect(await next.call(two, for: system) == nil)
        let fresh = try await next.reviewLocally(system)
        try await next.acceptLocally(fresh)
        let resumed = try matches(await next.call(two, for: system), id: 2, snippets: [speech.text])
        try #require(resumed)
        lab.onRead = { lab.exclusions.bundleIDs.insert(app) }
        let excluded = try matches(await next.call(two, for: system), id: 2, snippets: [])
        try #require(excluded)
        lab.exclusions = .defaults
        let restored = try matches(
            await next.call(two, for: system),
            id: 2,
            snippets: [speech.text]
        )
        try #require(restored)
        lab.onRead = {
            let removed = try db.transcripts.delete(from: at, to: end)
            try #require(removed == 2)
        }
        let deleted = try matches(await next.call(two, for: system), id: 2, snippets: [])
        try #require(deleted)
        let final = try await next.reviewLocally(screen)
        try await next.acceptLocally(final)
        let present = try matches(
            await next.call(one, for: screen),
            id: 1,
            snippets: ["Marigold screen [REDACTED:card]"]
        )
        try #require(present)
        let prior = lab.reads
        lab.onRead = { try next.consent.revoke() }
        #expect(await next.call(one, for: screen) == nil)
        #expect(await next.call(one, for: screen) == nil)
        #expect(lab.reads == prior + 1)
    }
}

extension RetainedConsentIntegrationTests {
    enum Transition: CaseIterable, Sendable {
        case unchanged, edit, delete, exclude, revoke, cancel
    }

    @Test(arguments: Transition.allCases)
    func deliveryWait(_ transition: Transition) async throws {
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
        let lab = SyntheticBinding()
        let binding = lab.selected
        lab.caller = binding
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let scope = Search.Scope(
            peer: .init(account: binding.account, client: binding.client),
            source: .screen,
            bundle: "fixture.notebook",
            since: start,
            until: start.addingTimeInterval(60)
        )
        let original = Moment(
            timestamp: start,
            appName: "Notebook",
            bundleID: scope.bundle,
            windowTitle: "Agenda",
            text: "Marigold summary\nEarlier detail",
            source: .accessibility
        )
        var changed = original
        changed.text = "Marigold summary\nRevised detail"
        let revision = changed
        try db.moments.insert(original)
        let host = LocalSearchTrial(lab, db: db) {
            [original, revision].map {
                .init(
                    nativeEvidence: .screen($0),
                    bundle: scope.bundle,
                    title: "Agenda",
                    url: nil,
                    isPrivate: false
                )
            }
        }
        guard case .review(let shown, let nonce) = try host.consent.start(), shown == binding else {
            Issue.record("Missing local approval")
            return
        }
        let proof = try host.consent.approveLocally(nonce)
        lab.proof = proof
        try host.consent.confirm(proof)
        let review = try await host.reviewLocally(scope)
        try await host.acceptLocally(review)
        let data = try request(7)
        let sink = DeliverySink {
            switch transition {
            case .unchanged: break
            case .edit:
                try db.moments.update(revision)
                let latest = try db.moments.search("Marigold").map(\.moment)
                let replaced = latest == [revision]
                try #require(replaced)
            case .delete:
                let removed = try db.moments.delete(from: start, to: scope.until)
                try #require(removed == 1)
            case .exclude: lab.exclusions.bundleIDs.insert(scope.bundle)
            case .revoke: try host.consent.revoke()
            case .cancel: withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let operation = Task { await host.call(data, for: scope, sink: sink) }
        let reply = await operation.value
        try #require(sink.chosen == 1)
        #expect(operation.isCancelled == (transition == .cancel))
        if transition == .unchanged {
            let correct = try matches(sink.received, id: 7, snippets: ["Marigold summary"])
            #expect(correct)
        } else {
            let withheld = sink.received == nil && reply == nil
            #expect(withheld)
        }
    }
}
