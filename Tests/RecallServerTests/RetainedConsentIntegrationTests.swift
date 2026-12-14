import Foundation
import RecallStorage
import Testing
import os

@testable import RecallCore
@testable import RecallServer

private typealias Binding = RemoteSearchBinding
private typealias Search = RetainedSearch

@MainActor
private final class SyntheticBinding: ProtectedSearchApprovals, RemoteSearchVerifier {
    let selected: Binding

    init(audience: Binding.Audience = .bot(UUID())) {
        selected = Binding(
            account: UUID(),
            client: UUID(),
            resource: UUID(),
            audience: audience,
            scope: .onDemandRetainedScreenTextAndTranscriptSearch,
            policyRevision: UUID(),
            context: .privateOwner
        )
    }

    func bot(_ id: UUID, resource: UUID? = nil, context: Binding.Context = .privateOwner) -> Binding
    {
        Binding(
            account: selected.account,
            client: selected.client,
            resource: resource ?? selected.resource,
            audience: .bot(id),
            scope: selected.scope,
            policyRevision: selected.policyRevision,
            context: context
        )
    }

    var caller: Binding?
    var proof: UUID?
    var exclusions = ExclusionList.defaults
    var time = ContinuousClock.now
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

    private weak var registered: DeliverySink?
    private var generation: UUID?

    func register(_ channel: DeliverySink) {
        registered = channel
        generation = UUID()
    }

    func rotateCredential() {
        generation = UUID()
    }

    func authenticatedCaller(for channel: ObjectIdentifier) throws -> (
        binding: Binding, generation: UUID
    ) {
        guard let registered, ObjectIdentifier(registered) == channel, let generation, let caller
        else { throw RemoteSearchConsent.Failure.denied }
        return (caller, generation)
    }

    func verifyRegisteredCaller(_ consent: RemoteSearchConsent) throws {
        guard let registered else { throw RemoteSearchConsent.Failure.denied }
        _ = try consent.verifiedCaller(for: ObjectIdentifier(registered))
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
private final class DeliverySink: RetainedSearchChannel {
    private let change: @MainActor () throws -> Void
    private(set) var waits = 0
    var available = true
    private(set) var received: Data?

    func send(_ data: Data) { received = data }

    init(_ change: @escaping @MainActor () throws -> Void) {
        self.change = change
    }

    func waitForCapacity() async -> Bool {
        waits += 1
        do {
            try change()
            return available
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
    let delivery: RetainedSearchDelivery

    init(
        _ lab: SyntheticBinding,
        db: RecallDatabase,
        origins: @escaping @Sendable () -> [Search.Origin]
    ) {
        self.lab = lab
        consent = RemoteSearchConsent(
            store: lab,
            verifier: lab,
            selection: lab.selected,
            now: { lab.time }
        )
        delivery = RetainedSearchDelivery(
            consent: consent,
            database: db,
            peer: .init(account: lab.selected.account, client: lab.selected.client),
            policy: { await lab.policy() },
            currentPolicy: { lab.exclusions },
            verifiedOrigins: origins
        )
    }

    func reviewLocally(_ scope: Search.Scope) async throws -> Search.Review {
        try #require(await delivery.reviewLocally(scope))
    }

    func acceptLocally(_ review: Search.Review) async throws {
        try #require(await delivery.acceptLocally(review))
    }

    func restart() async throws {
        try consent.prepareCleanRestart()
        await delivery.disconnect()
    }

    func call(_ data: Data, for scope: Search.Scope, sink: DeliverySink? = nil) async -> Data? {
        let destination = sink ?? DeliverySink {}
        lab.register(destination)
        await delivery.deliver(data, for: scope, on: destination)
        return destination.received
    }
}

@MainActor
struct RetainedConsentIntegrationTests {
    private func request(
        _ id: JSONValue,
        _ query: String = "Marigold",
        trace: Bool = false
    ) throws -> Data {
        var params: [String: JSONValue] = [
            "name": "search", "arguments": .object(["q": .string(query)]),
        ]
        if trace {
            params["_meta"] = .object([
                "gen_ai.conversation.id": .string(String(repeating: "c", count: 64)),
                "gen_ai.tool.call.id": "fixture-call-1",
            ])
        }
        return try ServerJSON.encoder.encode(
            JSONValue.object([
                "jsonrpc": "2.0", "id": id, "method": "tools/call", "params": .object(params),
            ])
        )
    }

    private func matches(
        _ data: Data?,
        id: JSONValue,
        snippets: [String],
        kind: String = "system"
    ) throws -> Bool {
        guard let data, data.count <= 2048 else { return false }
        let body = JSONValue.object([
            "exhaustive": .bool(false),
            "coverage": .string(
                "Partial keyword search of verified native sources in the approved app, time and stream. "
                    + "Browser pages, OCR and speech without source proof are omitted."
            ),
            "results": .array(
                snippets.map {
                    .object([
                        "kind": .string(kind),
                        "startedAt": .string(
                            Date(timeIntervalSince1970: 1_800_000_000).ISO8601Format()
                        ),
                        "snippet": .string($0),
                    ])
                }
            ),
        ])
        let text = String(decoding: try ServerJSON.encoder.encode(body), as: UTF8.self)
        return try JSONDecoder().decode(JSONValue.self, from: data)
            == .object([
                "jsonrpc": "2.0", "id": id,
                "result": .object([
                    "structuredContent": body,
                    "content": .array([.object(["type": "text", "text": .string(text)])]),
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
        let one = try request(.integer(1), trace: true)
        #expect(await first.call(one, for: screen) == nil)
        lab.proof = challenge
        try first.consent.confirm(challenge)
        let blocked = DeliverySink {}
        #expect(await first.call(one, for: screen, sink: blocked) == nil)
        let local = try await first.reviewLocally(screen)
        #expect(await first.call(one, for: screen, sink: blocked) == nil)
        #expect(blocked.waits == 0)
        #expect(lab.reads == 0)
        try await first.acceptLocally(local)
        let visible = try matches(
            await first.call(one, for: screen),
            id: .integer(1),
            snippets: ["Marigold screen [REDACTED:card]"],
            kind: "screen"
        )
        try #require(visible)
        let substitute = DeliverySink {}
        lab.register(blocked)
        await first.delivery.deliver(one, for: screen, on: substitute)
        #expect(substitute.waits == 0)
        #expect(substitute.received == nil)
        let atLimit = JSONValue.string(String(repeating: "a", count: 64))
        let empty = DeliverySink {}
        let noHits = try matches(
            await first.call(request(atLimit, "missing"), for: screen, sink: empty),
            id: atLimit,
            snippets: [],
            kind: "screen"
        )
        #expect(noHits)
        #expect(empty.waits == 1)
        for invalidID in [
            JSONValue.bool(true), .null, .string(""), .string(String(repeating: "a", count: 65)),
        ] {
            let invalid = try request(invalidID, trace: true)
            #expect(await first.call(invalid, for: screen, sink: blocked) == nil)
        }
        #expect(blocked.waits == 0)
        #expect(await first.call(one, for: system) == nil)
        #expect(await first.call(Data(repeating: 0, count: 513), for: screen) == nil)
        let oversized = one + Data(repeating: 32, count: 2049 - one.count)
        #expect(await first.call(oversized, for: screen) == nil)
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
        let two = try request(.integer(2))
        let known = try matches(
            await first.call(two, for: system),
            id: .integer(2),
            snippets: [speech.text]
        )
        try #require(known)
        let unknown = try matches(
            await first.call(request(.integer(3), "unknown"), for: system),
            id: .integer(3),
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
        #expect(throws: RemoteSearchConsent.Failure.self) {
            try next.consent.requireLocalPeer(account: peer.account, client: peer.client)
        }
        #expect(await next.call(two, for: system) == nil)
        lab.proof = proof
        try next.consent.confirm(proof)
        #expect(await next.call(two, for: system) == nil)
        let fresh = try await next.reviewLocally(system)
        try await next.acceptLocally(fresh)
        let resumed = try matches(
            await next.call(two, for: system),
            id: .integer(2),
            snippets: [speech.text]
        )
        try #require(resumed)
        lab.onRead = { lab.exclusions.bundleIDs.insert(app) }
        let excluded = try matches(await next.call(two, for: system), id: .integer(2), snippets: [])
        try #require(excluded)
        lab.exclusions = .defaults
        let restored = try matches(
            await next.call(two, for: system),
            id: .integer(2),
            snippets: [speech.text]
        )
        try #require(restored)
        lab.onRead = {
            let removed = try db.transcripts.delete(from: at, to: end)
            try #require(removed == 2)
        }
        let deleted = try matches(await next.call(two, for: system), id: .integer(2), snippets: [])
        try #require(deleted)
        let final = try await next.reviewLocally(screen)
        try await next.acceptLocally(final)
        let present = try matches(
            await next.call(one, for: screen),
            id: .integer(1),
            snippets: ["Marigold screen [REDACTED:card]"],
            kind: "screen"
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
        case unchanged, edit, delete, exclude, revoke, cancel, switchBot, switchResource,
            unavailable
        case rotateCredential, replaceChannel, staleSession, missingContext, accountOnly
        case renewProof, expireDuringOriginCheck, excludeDuringOriginCheck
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
        let lab = SyntheticBinding(audience: .account)
        let binding = lab.selected
        let botID = UUID()
        lab.caller = lab.bot(botID)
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
        let pending = OSAllocatedUnfairLock(initialState: false)
        let host = LocalSearchTrial(lab, db: db) {
            if pending.withLock({ $0 }) {
                MainActor.assumeIsolated {
                    if transition == .expireDuringOriginCheck {
                        lab.time += .seconds(300)
                    } else {
                        lab.exclusions.bundleIDs.insert(scope.bundle)
                    }
                }
            }
            return [original, revision].map {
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
        let data = try request("traced", trace: true)
        let replacement = DeliverySink {}
        let sink = DeliverySink {
            switch transition {
            case .unchanged, .unavailable: break
            case .renewProof:
                lab.time += .seconds(300)
                let challenge = try host.consent.renewProof()
                lab.proof = challenge
                try host.consent.confirm(challenge)
                try lab.verifyRegisteredCaller(host.consent)
            case .expireDuringOriginCheck, .excludeDuringOriginCheck:
                pending.withLock { $0 = true }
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
            case .switchBot:
                lab.caller = lab.bot(UUID())
                try lab.verifyRegisteredCaller(host.consent)
            case .switchResource: lab.caller = lab.bot(botID, resource: UUID())
            case .rotateCredential:
                lab.rotateCredential()
                try lab.verifyRegisteredCaller(host.consent)
            case .replaceChannel: lab.register(replacement)
            case .staleSession: _ = try lab.claimSession(UUID())
            case .missingContext: lab.caller = lab.bot(botID, context: .unknown)
            case .accountOnly: lab.caller = binding
            case .cancel: withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        sink.available = transition != .unavailable
        let operation = Task { await host.call(data, for: scope, sink: sink) }
        let reply = await operation.value
        try #require(sink.waits == 1)
        #expect(replacement.received == nil)
        #expect(operation.isCancelled == (transition == .cancel))
        if transition == .unchanged {
            let correct = try matches(
                sink.received,
                id: "traced",
                snippets: ["Marigold summary"],
                kind: "screen"
            )
            #expect(correct)
        } else {
            let withheld = sink.received == nil && reply == nil
            #expect(withheld)
            if transition == .renewProof {
                let fresh = await host.call(data, for: scope)
                #expect(fresh != nil)
            }
        }
    }
}
