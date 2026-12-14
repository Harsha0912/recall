import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallServer

private actor SearchPolicy {
    var current: ExclusionList? = .defaults
    private var action: (@Sendable () async throws -> Void)?

    func set(_ value: ExclusionList?) { current = value }

    func intercept(_ change: @escaping @Sendable () async throws -> Void) {
        action = change
    }

    func read() async -> ExclusionList? {
        let change = action
        action = nil
        do { try await change?() } catch {
            Issue.record("Synthetic policy change failed")
            return nil
        }
        return current
    }
}

struct RetainedSearchTests {
    typealias Host = RetainedSearch
    private let peer = Host.Peer(account: UUID(), client: UUID())
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let app = "fixture.notebook"

    private func scope(_ source: Host.Source, as other: Host.Peer? = nil) -> Host.Scope {
        Host.Scope(
            peer: other ?? peer,
            source: source,
            bundle: app,
            since: start,
            until: start.addingTimeInterval(60)
        )
    }

    private func fixture(_ body: (RecallDatabase) async throws -> Void) async throws {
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
        try await body(
            RecallDatabase(
                databaseURL: root.appendingPathComponent("test.db"),
                keyStore: InMemoryKeyStore()
            )
        )
    }

    @Test func individuallyAuthorizedSources() async throws {
        try await fixture { db in
            let at = start.addingTimeInterval(2)
            let end = at.addingTimeInterval(1)
            func screen(_ title: String, _ text: String) throws -> Moment {
                let row = Moment(
                    timestamp: at,
                    appName: "Notebook",
                    bundleID: app,
                    windowTitle: title,
                    text: text,
                    source: .accessibility
                )
                try db.moments.insert(row)
                return row
            }
            func speech(_ stream: AudioStream, _ text: String) throws -> TranscriptRecord {
                try db.transcripts.insert(
                    TranscriptRecord(stream: stream, startedAt: at, endedAt: end, text: text)
                )
            }
            let note = try screen("Agenda", "Marigold screen 4242.4242.4242.4242\nOther details")
            let privateNote = try screen("Restricted", "Marigold closed")
            _ = try screen("Agenda", "Marigold unverified")
            let spoken = try speech(.system, "Marigold speech 4242.4242.4242.4242")
            let mic = try speech(.mic, "Marigold microphone")
            let hidden = try speech(.system, "Marigold confidential")
            _ = try speech(.system, "Marigold unknown")
            let policy = SearchPolicy()
            var exclusions = ExclusionList.defaults
            exclusions.privateWindowMarkers.append("Restricted")
            exclusions.recordsPrivateWindows = true
            await policy.set(exclusions)
            let host = Host(database: db, peer: peer, policy: { await policy.read() }) { [app] in
                let screen = [note, privateNote].map {
                    Host.Origin(
                        nativeEvidence: .screen($0),
                        bundle: app,
                        title: $0.windowTitle,
                        url: nil,
                        isPrivate: false
                    )
                }
                return screen
                    + [spoken, mic, hidden].map {
                        Host.Origin(
                            nativeEvidence: .speech($0),
                            bundle: app,
                            title: "Agenda",
                            url: nil,
                            isPrivate: $0 == hidden
                        )
                    }
            }
            await host.setOnline(true)
            let screenScope = scope(.screen)
            let systemScope = scope(.speech(.system))
            let micScope = scope(.speech(.mic))
            func allow(_ request: Host.Scope) async throws -> Host.Approval {
                let review = try #require(await host.review(request))
                return try #require(await host.approve(review))
            }
            func hits(_ request: Host.Scope, _ grant: Host.Approval) async -> [String]? {
                await host.search("Marigold", scope: request, approval: grant)?.map(\.snippet)
            }
            let first = try await allow(screenScope)
            let screenOnly = await hits(screenScope, first) == ["Marigold screen [REDACTED:card]"]
            try #require(screenOnly)
            #expect(await hits(systemScope, first) == nil)
            let second = try await allow(systemScope)
            #expect(await hits(screenScope, first) == nil)
            #expect(await hits(micScope, second) == nil)
            let speechOnly = await hits(systemScope, second) == ["Marigold speech [REDACTED:card]"]
            try #require(speechOnly)
            exclusions.bundleIDs.insert(app)
            await policy.set(exclusions)
            #expect(await hits(systemScope, second) == [])
            await policy.set(nil)
            #expect(await hits(systemScope, second) == nil)
            await policy.set(.defaults)
            let third = try await allow(micScope)
            let micOnly = await hits(micScope, third) == ["Marigold microphone"]
            try #require(micOnly)
            await policy.intercept {
                let removed = try db.transcripts.delete(from: at, to: end)
                try #require(removed == 4)
            }
            #expect(await hits(micScope, third) == [])
            let fourth = try await allow(screenScope)
            await policy.intercept {
                let removed = try db.moments.delete(from: at, to: end)
                try #require(removed == 3)
            }
            #expect(await hits(screenScope, fourth) == [])
        }
    }

    @Test func interruptedApprovalsAndLimits() async throws {
        try await fixture { db in
            let policy = SearchPolicy()
            let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
            func service() -> Host {
                Host(
                    database: db,
                    peer: peer,
                    now: { clock.withLock { $0 } },
                    policy: { await policy.read() }
                )
            }
            let host = service()
            let request = scope(.speech(.system))
            #expect(await host.review(request) == nil)
            await host.setOnline(true)
            let old = try #require(await host.review(request))
            await host.setOnline(false)
            await host.setOnline(true)
            #expect(await host.approve(old) == nil)
            let expired = try #require(await host.review(request))
            clock.withLock { $0 += .seconds(60) }
            #expect(await host.approve(expired) == nil)
            func activate() async throws -> Host.Approval {
                let review = try #require(await host.review(request))
                let grant = try #require(await host.approve(review))
                #expect(await host.approve(review) == nil)
                return grant
            }
            let grant = try await activate()
            for other in [
                Host.Peer(account: UUID(), client: peer.client),
                Host.Peer(account: peer.account, client: UUID()),
            ] {
                let wrong = scope(.speech(.system), as: other)
                #expect(await host.review(wrong) == nil)
                #expect(await host.search("Marigold", scope: wrong, approval: grant) == nil)
            }
            #expect(await host.search("Marigold", scope: request, approval: nil) == nil)
            #expect(await host.search("*", scope: request, approval: grant) == nil)
            await policy.intercept { await host.revoke(grant) }
            #expect(await host.search("Marigold", scope: request, approval: grant) == nil)
            let next = try await activate()
            await policy.intercept { await host.setOnline(false) }
            #expect(await host.search("Marigold", scope: request, approval: next) == nil)
            await host.setOnline(true)
            #expect(await host.search("Marigold", scope: request, approval: next) == nil)
            let fresh = try await activate()
            let otherHost = service()
            await otherHost.setOnline(true)
            #expect(await otherHost.search("Marigold", scope: request, approval: fresh) == nil)
            for _ in 0..<10 {
                #expect(await host.search("Marigold", scope: request, approval: fresh) == [])
            }
            #expect(await host.search("Marigold", scope: request, approval: fresh) == nil)
            let last = try await activate()
            await policy.intercept { clock.withLock { $0 += .seconds(300) } }
            #expect(await host.search("Marigold", scope: request, approval: last) == nil)
        }
    }
}

extension RetainedSearchTests {
    @Test func boundedProjectionAndCurrentPolicy() async throws {
        try await fixture { db in
            let policy = SearchPolicy()
            let rows = try (1...8).map { index in
                let at = start.addingTimeInterval(Double(index))
                let text =
                    index == 1
                    ? "Marigold barred " + String(repeating: "a", count: 145)
                    : (index < 5 ? "Marigold barred" : "Marigold item")
                return try db.transcripts.insert(
                    TranscriptRecord(
                        stream: .system,
                        startedAt: at,
                        endedAt: index == 2
                            ? start.addingTimeInterval(61) : at.addingTimeInterval(1),
                        text: text
                    )
                )
            }
            let host = Host(database: db, peer: peer, policy: { await policy.read() }) { [app] in
                rows.enumerated().map { index, row in
                    .init(
                        nativeEvidence: .speech(row),
                        bundle: index == 2 ? "fixture.other" : app,
                        title: "Agenda",
                        url: index == 3 ? "https://example.invalid" : nil,
                        isPrivate: false
                    )
                }
            }
            await host.setOnline(true)
            let request = scope(.speech(.system))
            let review = try #require(await host.review(request))
            let grant = try #require(await host.approve(review))
            #expect(await host.search("barred", scope: request, approval: grant) == [])
            let found = await host.search("Marigold", scope: request, approval: grant)
            let verified = found?.map(\.startedAt) == rows.suffix(3).reversed().map(\.startedAt)
            try #require(verified)
            var blocked = ExclusionList.defaults
            blocked.privateWindowMarkers.append("Agenda")
            let current = blocked
            await policy.intercept { await policy.set(current) }
            #expect(await host.search("Marigold", scope: request, approval: grant) == [])
        }
    }
}
