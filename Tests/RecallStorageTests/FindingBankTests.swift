import os
import Foundation
import Testing

@testable import RecallStorage

struct FindingBankTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString
    )
    private let key = DatabaseKey.random()

    private func cleanup() throws {
        try FileManager.default.removeItem(at: directory)
    }

    @Test func contributionCorrectionAndConflict() throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? cleanup() }
        let source = try bank.register(
            project: "red",
            text: "Keep both options.",
            expires: .distantFuture,
            kind: .userDecision
        )
        let a = try bank.grant(author: "A", project: "red", permissions: [.contribute])
        let b = try bank.grant(
            author: "B",
            project: "red",
            permissions: [.read, .evidence, .contribute]
        )
        let text = "Option one " + String(repeating: "🏕️", count: 40)
        let first = try a.contribute(requestID: "1", sourceID: source, text: text)
        #expect(try a.contribute(requestID: "1", sourceID: source, text: text) == first)
        #expect(throws: FindingError.conflict) {
            try a.contribute(requestID: "1", sourceID: source, text: "Changed")
        }
        #expect(first.kind == "agentInterpretation")
        #expect(first.untrusted && first.author == "A")
        let preview = try #require(first.preview)
        #expect(preview.utf8.count <= 160 && text.hasPrefix(preview))
        #expect(try b.search(query: "OPTION").items == [first])
        let evidence = try b.evidence(id: first.id)
        #expect(evidence.sourceKind == .userDecision)
        #expect(evidence.untrusted && evidence.finding == text)
        #expect(throws: FindingError.unavailable) {
            try b.correct(requestID: "2", id: first.id, revision: 1, text: "Overwrite")
        }
        let contrary = try b.contribute(requestID: "1", sourceID: source, text: "Option two")
        let before = try b.changes()
        #expect(before.items == [first, contrary])
        let idle = try b.changes(cursor: before.cursor)
        #expect(idle.items.isEmpty && idle.cursor != nil)
        let edit = try a.correct(requestID: "2", id: first.id, revision: 1, text: "Option three")
        #expect(edit.revision == 2 && edit.id == first.id)
        #expect(
            try a.correct(requestID: "2", id: first.id, revision: 1, text: "Option three") == edit
        )
        #expect(throws: FindingError.conflict) {
            try a.correct(requestID: "3", id: first.id, revision: 1, text: "Stale")
        }
        #expect(throws: FindingError.conflict) {
            try a.contribute(requestID: "1", sourceID: source, text: text)
        }
        #expect(try b.changes(cursor: idle.cursor).items == [edit])
        #expect(try b.search(query: "Option one").items.isEmpty)
        #expect(try b.search(query: "Option").items == [edit, contrary])
        #expect(try b.evidence(id: first.id).text == "Keep both options.")
    }

    @Test func capabilitiesAndRevocation() throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? cleanup() }
        let source = try bank.register(project: "red", text: "source", expires: .distantFuture)
        let a = try bank.grant(author: "A", project: "red", permissions: [.contribute])
        let first = try a.contribute(requestID: "1", sourceID: source, text: "one")
        let b = try bank.grant(author: "B", project: "red", permissions: [.read])
        let c = try bank.grant(author: "C", project: "red")
        let d = try bank.grant(author: "D", project: "red", permissions: [.evidence])
        let e = try bank.grant(
            author: "A",
            project: "blue",
            permissions: [.read, .evidence, .contribute]
        )
        #expect(throws: FindingError.denied) { try a.changes() }
        #expect(throws: FindingError.denied) { try b.evidence(id: first.id) }
        #expect(throws: FindingError.denied) {
            try b.contribute(requestID: "1", sourceID: source, text: "one")
        }
        #expect(throws: FindingError.denied) { try c.search(query: "one") }
        #expect(throws: FindingError.denied) {
            try c.contribute(requestID: "1", sourceID: source, text: "one")
        }
        #expect(throws: FindingError.denied) { try d.evidence(id: first.id) }
        #expect(!d.allows(.evidence))
        #expect(try e.search(query: "one").items.isEmpty)
        #expect(try e.changes().items.isEmpty)
        #expect(throws: FindingError.unavailable) { try e.evidence(id: first.id) }
        #expect(throws: FindingError.unavailable) {
            try e.contribute(requestID: "1", sourceID: source, text: "one")
        }
        #expect(throws: FindingError.unavailable) {
            try e.correct(requestID: "1", id: first.id, revision: 1, text: "one")
        }
        let cursor = try b.changes().cursor
        #expect(throws: FindingError.invalid) { try e.changes(cursor: cursor) }
        try bank.revoke(b)
        try bank.revoke(a)
        #expect(!b.allows(.read))
        #expect(throws: FindingError.denied) { try b.changes(cursor: cursor) }
        #expect(throws: FindingError.denied) {
            try a.contribute(requestID: "1", sourceID: source, text: "one")
        }
    }

    @Test func removalCascadesAndCannotReplay() throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? cleanup() }
        let source = try bank.register(project: "red", text: "source", expires: .distantFuture)
        let a = try bank.grant(
            author: "A",
            project: "red",
            permissions: [.read, .contribute, .evidence]
        )
        let first = try a.contribute(requestID: "1", sourceID: source, text: "match one")
        let edit = try a.correct(requestID: "2", id: first.id, revision: 1, text: "match two")
        let other = try a.contribute(requestID: "3", sourceID: source, text: "match three")
        let cursor = try a.changes().cursor
        let search = try a.search(query: "match", limit: 1)
        try bank.remove(sourceID: source)
        try bank.remove(sourceID: source)
        let deleted = try a.changes(cursor: cursor).items
        #expect(Set(deleted.map(\.id)) == [edit.id, other.id])
        #expect(deleted.count == 2)
        #expect(
            deleted.allSatisfy {
                $0.deleted && $0.sourceID == nil && $0.preview == nil && $0.author == nil
            }
        )
        #expect(try a.search(query: "match", cursor: search.cursor).items.isEmpty)
        #expect(throws: FindingError.unavailable) { try a.evidence(id: edit.id) }
        #expect(throws: FindingError.unavailable) {
            try a.contribute(requestID: "1", sourceID: source, text: "match one")
        }
        #expect(throws: FindingError.unavailable) {
            try a.correct(requestID: "2", id: first.id, revision: 1, text: "match two")
        }
        let db = try Database(url: directory.appendingPathComponent("findings.sqlite"), key: key)
        let rows = try db.prepare(
            "SELECT count(*) FROM findings WHERE body IS NOT NULL OR request IS NOT NULL OR preview IS NOT NULL"
        )
        #expect(try rows.step())
        #expect(rows.int(at: 0) == 0)
        let check = try db.prepare("PRAGMA integrity_check")
        #expect(try check.step())
        #expect(check.string(at: 0) == "ok")
    }

    @Test func identicalClaimsKeepDistinctSourcesAcrossPagesAndChanges() throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? cleanup() }
        let old = try bank.register(project: "red", text: "old", expires: .distantFuture)
        let new = try bank.register(project: "red", text: "new", expires: .distantFuture)
        let a = try bank.grant(
            author: "A",
            project: "red",
            permissions: [.read, .contribute, .evidence]
        )
        let first = try a.contribute(requestID: "1", sourceID: old, text: "Delta one")
        let second = try a.contribute(requestID: "2", sourceID: old, text: "Delta two")
        let latest = try a.contribute(requestID: "3", sourceID: new, text: "Delta two")
        let feed = try a.changes()
        #expect(feed.items == [first, second, latest])
        #expect(try a.evidence(id: second.id).text == "old")
        #expect(try a.evidence(id: latest.id).text == "new")
        let page = try a.search(query: "Delta", limit: 1)
        #expect(page.items == [latest] && page.hasMore)
        let cursor = try #require(page.cursor)
        let late = try a.contribute(requestID: "4", sourceID: new, text: "Delta one")
        let tail = try a.search(query: "Delta", cursor: cursor, limit: 1)
        #expect(tail.items == [first] && tail.cursor == nil && !tail.hasMore)
        #expect(try a.search(query: "Delta").items == [late, latest])
        let edit = try a.correct(requestID: "5", id: late.id, revision: 1, text: "Delta three")
        #expect(try a.search(query: "Delta").items == [edit, latest, first])
        #expect(try a.changes(cursor: feed.cursor).items == [edit])
        try bank.remove(sourceID: new)
        #expect(try a.search(query: "Delta").items == [second, first])
        #expect(try a.search(query: "Delta", cursor: cursor).items == [second, first])
        #expect(throws: FindingError.unavailable) { try a.evidence(id: latest.id) }
        #expect(try a.evidence(id: second.id).text == "old")
    }

    @Test func onlyFullClaimsWithMatchingAuthorProjectAndSourceKindCollapse() throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? cleanup() }
        let source = try bank.register(project: "red", text: "source", expires: .distantFuture)
        let decision = try bank.register(
            project: "red",
            text: "decision",
            expires: .distantFuture,
            kind: .userDecision
        )
        let a = try bank.grant(author: "A", project: "red", permissions: [.contribute])
        let b = try bank.grant(author: "B", project: "red", permissions: [.contribute])
        let reader = try bank.grant(author: "C", project: "red", permissions: [.read])
        let expanded = try bank.grant(author: "C", project: "red", permissions: [.read, .evidence])
        let prefix = String(repeating: "note ", count: 32)
        let text = prefix + "yes"
        let first = try a.contribute(requestID: "1", sourceID: source, text: text)
        let same = try a.contribute(requestID: "2", sourceID: source, text: text)
        let conflict = try a.contribute(requestID: "3", sourceID: source, text: prefix + "no")
        let other = try b.contribute(requestID: "1", sourceID: source, text: text)
        let chosen = try a.contribute(requestID: "4", sourceID: decision, text: text)
        let blue = try bank.register(project: "blue", text: "other", expires: .distantFuture)
        let writer = try bank.grant(author: "A", project: "blue", permissions: [.contribute])
        _ = try writer.contribute(requestID: "1", sourceID: blue, text: text)
        #expect(first.preview == conflict.preview)
        #expect(try reader.search(query: "note").items == [chosen, other, conflict, same, first])
        #expect(try expanded.search(query: "note").items == [chosen, other, conflict, same])
        #expect(try expanded.search(query: "yes").items == [chosen, other, same])
        #expect(try reader.search(query: "yes").items.isEmpty)
    }

    @Test func sealedPaginationAndBounds() throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? cleanup() }
        let source = try bank.register(project: "red", text: "source", expires: .distantFuture)
        let a = try bank.grant(author: "A", project: "red", permissions: [.read, .contribute])
        let b = try bank.grant(author: "B", project: "red", permissions: [.read])
        var items: [FindingPreview] = []
        for index in 1...8 {
            items.append(
                try a.contribute(requestID: String(index), sourceID: source, text: "key \(index)")
            )
        }
        let page = try a.search(query: "key", limit: 4)
        let cursor = try #require(page.cursor)
        #expect(page.hasMore && page.items == Array(items.suffix(4).reversed()))
        let feed = try a.changes(limit: 4)
        #expect(feed.hasMore && feed.items == Array(items.prefix(4)))
        let extra = try a.contribute(requestID: "9", sourceID: source, text: "key extra")
        let last = try a.search(query: "key", cursor: cursor)
        #expect(last.items == Array(items.prefix(4).reversed()))
        #expect(!last.hasMore && last.cursor == nil)
        #expect(try a.changes(cursor: feed.cursor).items == Array(items.suffix(4)) + [extra])
        #expect(throws: FindingError.invalid) { try b.search(query: "key", cursor: cursor) }
        #expect(throws: FindingError.invalid) { try a.search(query: "different", cursor: cursor) }
        #expect(throws: FindingError.invalid) { try a.changes(cursor: cursor) }
        #expect(throws: FindingError.invalid) { try a.changes(cursor: "invalid") }
        #expect(throws: FindingError.invalid) { try a.search(query: "  ") }
        #expect(throws: FindingError.invalid) { try a.changes(limit: 11) }
        #expect(throws: FindingError.invalid) { try a.search(query: "key", limit: 0) }
        #expect(throws: FindingError.invalid) {
            try a.contribute(
                requestID: "10",
                sourceID: source,
                text: String(repeating: "a", count: 513)
            )
        }
    }

    @Test func expiryPersistsAfterClockRollback() throws {
        defer { try? cleanup() }
        let cursor: String
        let id: String
        do {
            let bank = try FindingBank(
                directory: directory,
                key: key,
                now: { Date(timeIntervalSince1970: 10) }
            )
            let source = try bank.register(
                project: "red",
                text: "source",
                expires: Date(timeIntervalSince1970: 11)
            )
            let a = try bank.grant(author: "A", project: "red", permissions: [.read, .contribute])
            id = try a.contribute(requestID: "1", sourceID: source, text: "needle").id
            cursor = try #require(a.changes().cursor)
        }
        #expect(throws: StorageError.wrongKey) {
            try FindingBank(directory: directory, key: DatabaseKey.random())
        }
        do {
            let bank = try FindingBank(
                directory: directory,
                key: key,
                now: { Date(timeIntervalSince1970: 11) }
            )
            let a = try bank.grant(author: "A", project: "red", permissions: [.read])
            let removed = try a.changes(cursor: cursor).items
            #expect(removed.count == 1 && removed.first?.id == id && removed.first?.deleted == true)
        }
        let bank = try FindingBank(
            directory: directory,
            key: key,
            now: { Date(timeIntervalSince1970: 10) }
        )
        let a = try bank.grant(author: "A", project: "red", permissions: [.read])
        #expect(try a.search(query: "needle").items.isEmpty)
    }

    @Test func masksBeforeSearchAndTruncation() throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? cleanup() }
        let secret = "gh" + "p_" + String(repeating: "Ab3dE5", count: 6)
        let source = try bank.register(project: "red", text: secret, expires: .distantFuture)
        let a = try bank.grant(
            author: "A",
            project: "red",
            permissions: [.read, .contribute, .evidence]
        )
        let body = String(repeating: "note ", count: 29) + secret
        let result = try a.contribute(requestID: "1", sourceID: source, text: body)
        #expect(result.preview?.contains("[REDACTED") == true)
        #expect(try a.search(query: "Ab3dE5").items.isEmpty)
        let evidence = try a.evidence(id: result.id)
        #expect(!evidence.finding.contains(secret) && !evidence.text.contains(secret))
    }

    @Test func refusesNonPrivateOrSharedDirectory() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? cleanup() }
        let sentinel = directory.appendingPathComponent("unrelated")
        try Data().write(to: sentinel)
        #expect(throws: FindingError.denied) { try FindingBank(directory: directory, key: key) }
        try FileManager.default.removeItem(at: sentinel)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: directory.path
        )
        #expect(throws: FindingError.denied) { try FindingBank(directory: directory, key: key) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func failedRequestCannotUndoExpiry() throws {
        let time = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 10))
        let bank = try FindingBank(directory: directory, key: key, now: { time.withLock { $0 } })
        defer { try? cleanup() }
        let source = try bank.register(
            project: "red",
            text: "unavailable",
            expires: Date(timeIntervalSince1970: 11)
        )
        let a = try bank.grant(
            author: "A",
            project: "red",
            permissions: [.read, .contribute, .evidence]
        )
        let item = try a.contribute(requestID: "1", sourceID: source, text: "needle")
        time.withLock { $0 = Date(timeIntervalSince1970: 11) }
        #expect(throws: FindingError.unavailable) { try a.evidence(id: item.id) }
        time.withLock { $0 = Date(timeIntervalSince1970: 10) }
        #expect(try a.search(query: "needle").items.isEmpty)
        #expect(try a.changes().items.first?.deleted == true)
    }

    @Test func concurrentRetriesCreateOneRevision() async throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? cleanup() }
        let source = try bank.register(project: "red", text: "source", expires: .distantFuture)
        let a = try bank.grant(author: "A", project: "red", permissions: [.read, .contribute])
        async let left = a.contribute(requestID: "same", sourceID: source, text: "needle")
        async let right = a.contribute(requestID: "same", sourceID: source, text: "needle")
        let (first, second) = try await (left, right)
        #expect(first == second)
        #expect(try a.changes().items == [first])
    }

    @Test func searchChecksVisibleTextBeforePagination() throws {
        let bank = try FindingBank(directory: directory, key: key)
        defer { try? cleanup() }
        let source = try bank.register(project: "red", text: "source", expires: .distantFuture)
        let writer = try bank.grant(author: "A", project: "red", permissions: [.contribute])
        let reader = try bank.grant(author: "B", project: "red", permissions: [.read])
        let expanded = try bank.grant(author: "B", project: "red", permissions: [.read, .evidence])
        let prefix = String(repeating: "note ", count: 31)
        let hidden = try writer.contribute(
            requestID: "1",
            sourceID: source,
            text: prefix + "🏕️ suffix needle"
        )
        #expect(hidden.preview == prefix)
        let first = try writer.contribute(requestID: "2", sourceID: source, text: "needle one")
        let last = try writer.contribute(requestID: "3", sourceID: source, text: "needle two")
        let latest = try writer.contribute(
            requestID: "4",
            sourceID: source,
            text: prefix + "🏕️ needle"
        )
        #expect(try reader.search(query: "🏕").items.isEmpty)
        #expect(try reader.search(query: "suffix").items.isEmpty)
        #expect(try expanded.search(query: "suffix").items == [hidden])
        let page = try reader.search(query: "needle", limit: 1)
        #expect(page.items == [last] && page.hasMore)
        let cursor = try #require(page.cursor)
        let next = try reader.search(query: "needle", cursor: cursor, limit: 1)
        #expect(next.items == [first] && !next.hasMore && next.cursor == nil)
        let full = try expanded.search(query: "needle", limit: 1)
        #expect(full.items == [latest])
        let privileged = try #require(full.cursor)
        #expect(
            try expanded.search(query: "needle", cursor: privileged).items == [last, first, hidden]
        )
        #expect(throws: FindingError.invalid) {
            try reader.search(query: "needle", cursor: privileged)
        }
    }

    @Test(arguments: ["expiry", "text", "project", "remove"])
    func hostFailureCannotUndoExpiry(_ failure: String) throws {
        let time = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 10))
        let bank = try FindingBank(directory: directory, key: key, now: { time.withLock { $0 } })
        defer { try? cleanup() }
        let boundary = Date(timeIntervalSince1970: 11)
        let source = try bank.register(project: "red", text: "source", expires: boundary)
        let a = try bank.grant(
            author: "A",
            project: "red",
            permissions: [.read, .contribute, .evidence]
        )
        let item = try a.contribute(requestID: "1", sourceID: source, text: "needle")
        let cursor = try #require(a.changes().cursor)
        time.withLock { $0 = boundary }
        #expect(throws: FindingError.invalid) {
            if failure == "remove" {
                try bank.remove(sourceID: "invalid")
            } else {
                _ = try bank.register(
                    project: failure == "project" ? "" : "red",
                    text: failure == "text" ? "" : "new",
                    expires: failure == "expiry" ? boundary : .distantFuture
                )
            }
        }
        time.withLock { $0 = Date(timeIntervalSince1970: 10) }
        #expect(try a.search(query: "needle").items.isEmpty)
        #expect(throws: FindingError.unavailable) { try a.evidence(id: item.id) }
        let page = try a.changes(cursor: cursor)
        #expect(page.items.count == 1 && page.items.first?.id == item.id)
        #expect(page.items.first?.deleted == true && page.items.first?.preview == nil)
        #expect(try a.changes(cursor: page.cursor).items.isEmpty)
    }
}
