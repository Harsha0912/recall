import Foundation
import Testing

@testable import RecallStorage

struct FindingSourceTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString
    )
    private let key = DatabaseKey.random()

    @Test func sourceCursorsAreIndependentAndBoundToClientProjectAndView() throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try bank.grant(author: "A", project: "red", permissions: [.sources, .read])
        let b = try bank.grant(author: "B", project: "red", permissions: [.sources, .evidence])
        let other = try bank.grant(author: "A", project: "blue", permissions: [.sources])
        let empty = try a.sourceChanges()
        #expect(!empty.hasMore && empty.items.isEmpty)
        let first = try bank.register(project: "red", text: "First", expires: .distantFuture)
        let foreign = try bank.register(project: "blue", text: "Hidden", expires: .distantFuture)
        let second = try bank.register(project: "red", text: "Second", expires: .distantFuture)
        let page = try a.sourceChanges(cursor: empty.cursor, limit: 1)
        #expect(page.items.map(\.sourceID) == [first])
        #expect(page.hasMore && page.cursor.count == empty.cursor.count)
        #expect(try a.sourceChanges(cursor: empty.cursor, limit: 1).items == page.items)
        let late = try bank.register(project: "red", text: "Earlier event", expires: .distantFuture)
        let peer = try b.sourceChanges()
        #expect(peer.items.map(\.sourceID) == [first, second])
        #expect(try b.sourceChanges(cursor: peer.cursor).items.map(\.sourceID) == [late])
        let last = try a.sourceChanges(cursor: page.cursor)
        #expect(!last.hasMore && last.items.map(\.sourceID) == [second, late])
        #expect(try a.sourceChanges(cursor: last.cursor).items.isEmpty)
        #expect(throws: FindingError.invalid) { try b.sourceChanges(cursor: page.cursor) }
        #expect(throws: FindingError.invalid) { try other.sourceChanges(cursor: page.cursor) }
        #expect(throws: FindingError.invalid) { try a.changes(cursor: page.cursor) }
        let findings = try a.changes()
        #expect(throws: FindingError.invalid) { try a.sourceChanges(cursor: findings.cursor) }
        #expect(throws: FindingError.denied) { try a.sourceEvidence(sourceID: first) }
        #expect(throws: FindingError.unavailable) { try b.sourceEvidence(sourceID: foreign) }
        try bank.remove(sourceID: foreign)
        #expect(try a.sourceChanges(cursor: last.cursor).items.isEmpty)
        try bank.revoke(b)
        #expect(throws: FindingError.denied) { try b.sourceChanges(cursor: peer.cursor) }
        #expect(throws: FindingError.denied) { try b.sourceEvidence(sourceID: first) }
    }

    @Test func sourcePageLimitsAndMaskingFailuresDoNotLoseLaterItems() throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = try bank.grant(
            author: "A",
            project: "red",
            permissions: [.sources, .evidence]
        )
        let hidden = try bank.register(project: "red", text: "\u{2063}", expires: .distantFuture)
        let text = String(repeating: "🌲", count: 512)
        for _ in 0..<10 {
            _ = try bank.register(project: "red", text: text, expires: .distantFuture)
        }
        #expect(throws: FindingError.invalid) { try client.sourceChanges(limit: 0) }
        #expect(throws: FindingError.invalid) { try client.sourceChanges(limit: 11) }
        let page = try client.sourceChanges(limit: 10)
        #expect(page.hasMore && page.items.count == 10)
        let first = try #require(page.items.first)
        #expect(first.sourceID == hidden && !first.deleted && first.preview == nil)
        #expect(throws: FindingError.invalid) { try client.sourceEvidence(sourceID: hidden) }
        let next = try client.sourceChanges(cursor: page.cursor)
        try #require(next.items.count == 1 && !next.hasMore)
        #expect(next.items[0].preview == String(text.prefix(40)))
        #expect(try client.sourceEvidence(sourceID: next.items[0].sourceID).text == text)
        let changed = (page.cursor.first == "A" ? "B" : "A") + String(page.cursor.dropFirst())
        #expect(throws: FindingError.invalid) { try client.sourceChanges(cursor: changed) }
    }

    @Test func sourceReplacementsAndWithdrawalsSurviveReopening() throws {
        let start = Date(timeIntervalSince1970: 100)
        let boundary = start.addingTimeInterval(10)
        let cursor: String
        let original: String
        let removed: String
        let expired: String
        let replacement: String
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let bank = try FindingBank(directory: directory, key: key, now: { start })
            let client = try bank.grant(
                author: "A",
                project: "red",
                permissions: [.sources, .evidence, .read, .contribute]
            )
            original = try bank.register(
                project: "red",
                text: "Old",
                expires: .distantFuture,
                kind: .userDecision
            )
            removed = try bank.register(project: "red", text: "Private", expires: .distantFuture)
            expired = try bank.register(project: "red", text: "Temporary", expires: boundary)
            let claim = try client.contribute(requestID: "one", sourceID: original, text: "Old")
            cursor = try client.sourceChanges(limit: 10).cursor
            #expect(throws: FindingError.invalid) {
                try bank.replace(sourceID: original, text: "Invalid", expires: start)
            }
            #expect(try client.sourceEvidence(sourceID: original).text == "Old")
            #expect(try client.sourceChanges(cursor: cursor).items.isEmpty)
            replacement = try bank.replace(sourceID: original, text: "New", expires: .distantFuture)
            #expect(replacement != original)
            #expect(throws: FindingError.unavailable) { try client.evidence(id: claim.id) }
            try bank.remove(sourceID: removed)
            try bank.remove(sourceID: removed)
        }
        let bank = try FindingBank(directory: directory, key: key, now: { boundary })
        let client = try bank.grant(
            author: "A",
            project: "red",
            permissions: [.sources, .evidence]
        )
        let page = try client.sourceChanges(cursor: cursor, limit: 10)
        #expect(page.items.map(\.sourceID) == [original, replacement, removed, expired])
        #expect(page.items.filter(\.deleted).count == 3)
        for item in page.items where item.deleted {
            #expect(item.preview == nil && item.sourceKind == nil)
            #expect(throws: FindingError.unavailable) {
                try client.sourceEvidence(sourceID: item.sourceID)
            }
        }
        let evidence = try client.sourceEvidence(sourceID: replacement)
        #expect(evidence.sourceKind == .userDecision && evidence.text == "New")
        #expect(try client.sourceChanges(cursor: page.cursor).items.isEmpty)
    }

    @Test func legacySourceUpgradeIndexesOnlySurvivingObservations() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let time = Date(timeIntervalSince1970: 100)
        let first: String
        let second: String
        do {
            let db = try Database(
                url: directory.appendingPathComponent("findings.sqlite"),
                key: key
            )
            try db.execute(FindingStore.schema)
            let store = FindingStore(db: db, now: time.addingTimeInterval(-1))
            func add(_ text: String, until: Date = .distantFuture) throws -> String {
                try store.register(project: "red", text: text, expires: until, kind: .observation)
            }
            first = try add("First")
            try store.remove(add("Removed"))
            _ = try add("Expired", until: time)
            second = try add("Second")
        }
        for _ in 0..<2 {
            let bank = try FindingBank(directory: directory, key: key, now: { time })
            let client = try bank.grant(author: "A", project: "red", permissions: [.sources])
            let page = try client.sourceChanges()
            #expect(!page.hasMore && page.items.map(\.sourceID) == [first, second])
            #expect(page.items.map(\.preview) == ["First", "Second"])
        }
    }
}
