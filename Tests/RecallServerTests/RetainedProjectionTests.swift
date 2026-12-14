import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallServer

private actor ProjectionPolicy {
    private var action: (@Sendable () async throws -> Void)?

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
        return .defaults
    }
}

struct RetainedProjectionTests {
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

    @Test(arguments: [0, 1, 2])
    func screenRequiresOneMatchingSource(proofCount: Int) async throws {
        try await fixture { db in
            let row = Moment(
                timestamp: start,
                appName: "Notebook",
                bundleID: app,
                windowTitle: "Agenda",
                text: "Marigold agenda",
                source: .accessibility
            )
            try db.moments.insert(row)
            let proof = Host.Origin(
                nativeEvidence: .screen(row),
                bundle: app,
                title: "Agenda",
                url: nil,
                isPrivate: false
            )
            let host = Host(database: db, peer: peer, policy: { .defaults }) {
                Array(repeating: proof, count: proofCount)
            }
            await host.setOnline(true)
            let request = scope(.screen)
            let review = try #require(await host.review(request))
            let grant = try #require(await host.approve(review))
            let batch = try #require(
                await host.prepare("Marigold", scope: request, approval: grant)
            )
            #expect(batch.hits.map(\.snippet) == (proofCount == 1 ? ["Marigold agenda"] : []))
            #expect(batch.coverage.contains("Partial"))
        }
    }

    @Test func shortMatchAfterOversizeLine() async throws {
        try await fixture { db in
            let row = Moment(
                timestamp: start,
                appName: "Notebook",
                bundleID: app,
                windowTitle: "Agenda",
                text: "Marigold " + String(repeating: "a", count: 152) + "\nMarigold short",
                source: .accessibility
            )
            try db.moments.insert(row)
            let host = Host(database: db, peer: peer, policy: { .defaults }) { [app] in
                [
                    .init(
                        nativeEvidence: .screen(row),
                        bundle: app,
                        title: "Agenda",
                        url: nil,
                        isPrivate: false
                    )
                ]
            }
            await host.setOnline(true)
            let request = scope(.screen)
            let review = try #require(await host.review(request))
            let grant = try #require(await host.approve(review))
            let result = await host.search("Marigold", scope: request, approval: grant)
            let recovered = result?.map(\.snippet) == ["Marigold short"]
            #expect(recovered)
        }
    }

    @Test func otherStreamCannotDisplaceRequestedSpeech() async throws {
        try await fixture { db in
            let rows = try (0...9).map { offset in
                let time = start.addingTimeInterval(Double(offset))
                return try db.transcripts.insert(
                    TranscriptRecord(
                        stream: offset == 0 ? .system : .mic,
                        startedAt: time,
                        endedAt: time.addingTimeInterval(1),
                        text: "Marigold phrase"
                    )
                )
            }
            let firstPage = try db.transcripts.search("Marigold", limit: 9)
            let displaced =
                firstPage.count == 9 && firstPage.allSatisfy { $0.record.stream == .mic }
            try #require(displaced)
            let host = Host(database: db, peer: peer, policy: { .defaults }) { [app] in
                [
                    .init(
                        nativeEvidence: .speech(rows[0]),
                        bundle: app,
                        title: "Agenda",
                        url: nil,
                        isPrivate: false
                    )
                ]
            }
            await host.setOnline(true)
            let request = scope(.speech(.system))
            let review = try #require(await host.review(request))
            let grant = try #require(await host.approve(review))
            let result = await host.search("Marigold", scope: request, approval: grant)
            let recovered = result?.map(\.startedAt) == [start]
            #expect(recovered)
        }
    }

    @Test func sameIdentityCorrectionDuringPolicyRead() async throws {
        try await fixture { db in
            let original = Moment(
                timestamp: start,
                appName: "Notebook",
                bundleID: app,
                windowTitle: "Agenda",
                text: "Marigold original",
                source: .accessibility
            )
            try db.moments.insert(original)
            var edit = original
            edit.text = "Marigold revised"
            let revised = edit
            let policy = ProjectionPolicy()
            let host = Host(database: db, peer: peer, policy: { await policy.read() }) { [app] in
                [original, revised].map {
                    .init(
                        nativeEvidence: .screen($0),
                        bundle: app,
                        title: "Agenda",
                        url: nil,
                        isPrivate: false
                    )
                }
            }
            await host.setOnline(true)
            let request = scope(.screen)
            let review = try #require(await host.review(request))
            let grant = try #require(await host.approve(review))
            let before = await host.search("Marigold", scope: request, approval: grant)
            let initial = before?.map(\.snippet) == [original.text]
            try #require(initial)
            await policy.intercept { try db.moments.update(revised) }
            let during = await host.search("Marigold", scope: request, approval: grant)
            #expect(during?.isEmpty == true)
            let after = await host.search("Marigold", scope: request, approval: grant)
            let corrected = after?.map(\.snippet) == [revised.text]
            #expect(corrected)
        }
    }
}
