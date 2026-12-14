import Foundation
import RecallCore
import Testing

@testable import RecallServer
@testable import RecallStorage

@MainActor
struct RetainedEnqueueTests {
    private typealias Host = RetainedSearch
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let bundle = "fixture.notebook"

    private func fixture(_ body: (RecallDatabase, RecallDatabase) async throws -> Void) async throws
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
                Issue.record("Fixture cleanup failed")
            }
        }
        let url = root.appendingPathComponent("test.db")
        let keys = InMemoryKeyStore()
        let db = try RecallDatabase(databaseURL: url, keyStore: keys)
        let rival = try RecallDatabase(databaseURL: url, keyStore: keys)
        rival.database.setBusyTimeout(milliseconds: 0)
        try await body(db, rival)
    }

    private func prepare(
        _ db: RecallDatabase,
        _ source: Host.Source,
        _ evidence: [Host.Evidence]
    ) async throws -> Host.Prepared {
        let peer = Host.Peer(account: UUID(), client: UUID())
        let scope = Host.Scope(
            peer: peer,
            source: source,
            bundle: bundle,
            since: start,
            until: start.addingTimeInterval(60)
        )
        let host = Host(database: db, peer: peer, policy: { .defaults }) { [bundle] in
            evidence.map {
                Host.Origin(
                    nativeEvidence: $0,
                    bundle: bundle,
                    title: "Agenda",
                    url: nil,
                    isPrivate: false
                )
            }
        }
        await host.setOnline(true)
        let review = try #require(await host.review(scope))
        let grant = try #require(await host.approve(review))
        let batch = try #require(await host.prepare("Marigold", scope: scope, approval: grant))
        try #require(batch.hits.count == evidence.count)
        return batch
    }

    @Test func editedRowInvalidatesEntireBatch() async throws {
        try await fixture { db, rival in
            let rows = try (1...3).map { index in
                let row = Moment(
                    timestamp: start.addingTimeInterval(Double(index)),
                    appName: "Notebook",
                    bundleID: bundle,
                    windowTitle: "Agenda",
                    text: "Marigold \(index)\nOriginal",
                    source: .accessibility
                )
                try db.moments.insert(row)
                return row
            }
            let batch = try await prepare(db, .screen, rows.map(Host.Evidence.screen))
            var sent = 0
            var policy = ExclusionList.defaults
            policy.bundleIDs.insert(bundle)
            batch.enqueueIfCurrent(policy) { Issue.record("Excluded app sent") }
            batch.enqueueIfCurrent(.defaults) { sent += 1 }
            #expect(sent == 1)
            var changed = rows[1]
            changed.text = "Marigold 2\nRevised"
            try rival.moments.update(changed)
            batch.enqueueIfCurrent(.defaults) { Issue.record("Superseded evidence sent") }
        }
    }

    @Test func writerCannotCommitBetweenValidationAndHandoff() async throws {
        try await fixture { db, rival in
            let end = start.addingTimeInterval(1)
            let speech = try db.transcripts.insert(
                TranscriptRecord(stream: .system, startedAt: start, endedAt: end, text: "Marigold")
            )
            let batch = try await prepare(db, .speech(.system), [.speech(speech)])
            db.database.setBusyTimeout(milliseconds: 3210)
            func timeout() throws -> Int {
                let statement = try db.database.prepare("PRAGMA busy_timeout")
                try #require(try statement.step())
                return statement.int(at: 0)
            }
            try rival.inTransaction {
                let before = ContinuousClock.now
                batch.enqueueIfCurrent(.defaults) { Issue.record("Sent during rival write") }
                #expect(before.duration(to: .now) < .seconds(1))
            }
            #expect(try timeout() == 3210)
            var sent = 0
            batch.enqueueIfCurrent(.defaults) {
                do {
                    _ = try rival.transcripts.delete(from: start, to: end)
                    Issue.record("Delete committed during enqueue")
                } catch {
                    #expect(BusyRetry.isBusy(error))
                }
                sent += 1
            }
            #expect(sent == 1)
            #expect(try timeout() == 3210)
            let removed = try rival.transcripts.delete(from: start, to: end)
            try #require(removed == 1)
            batch.enqueueIfCurrent(.defaults) { Issue.record("Deleted transcript sent") }
        }
    }
}
