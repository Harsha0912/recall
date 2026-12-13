import Foundation
import Testing

@testable import RecallStorage

struct FindingManifestTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString
    )
    private let key = DatabaseKey.random()

    private func open(day: Int = 0) throws -> FindingBank {
        let time = Date(timeIntervalSince1970: Double(day) * 86_400)
        return try FindingBank(linkedDirectory: directory, key: key, now: { time })
    }

    private func client(_ bank: FindingBank, project: String = "red") throws -> FindingSession {
        try bank.grant(
            author: "writer",
            project: project,
            permissions: [.read, .sources, .evidence, .contribute]
        )
    }

    @Test func legacyBankCannotRegisterLinksOrBeOpenedAsLinked() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let raw: String
        do {
            let legacy = try FindingBank(directory: directory, key: key)
            raw = try legacy.register(project: "red", text: "Original", expires: .distantFuture)
            #expect(throws: FindingError.denied) {
                try legacy.registerManifest(project: "red", text: "Rejected", observationIDs: [raw])
            }
        }
        #expect(throws: FindingError.denied) { try open() }
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(files == ["findings.sqlite"])
        let legacy = try FindingBank(directory: directory, key: key)
        #expect(try client(legacy).sourceEvidence(sourceID: raw).text == "Original")
        try legacy.remove(sourceID: raw)
        #expect(try client(legacy).sourceChanges().items.first?.deleted == true)
    }

    @Test func legacyExpiryAndRemovalCannotRunAgainstLinkedStore() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let original: String
        let claim: String
        do {
            let bank = try open()
            original = try bank.register(
                project: "red",
                text: "Raw",
                expires: Date(timeIntervalSince1970: 90 * 86_400)
            )
            let manifest = try bank.registerManifest(
                project: "red",
                text: "References",
                observationIDs: [original]
            )
            claim = try client(bank).contribute(
                requestID: "one",
                sourceID: manifest,
                text: "Summary"
            ).id
        }
        for day in [1, 91] {
            let time = Date(timeIntervalSince1970: Double(day) * 86_400)
            do {
                let bank = try open(day: day)
                #expect(try client(bank).evidence(id: claim).text == "References")
            }
            #expect(throws: FindingError.denied) {
                let legacy = try FindingBank(directory: directory, key: key, now: { time })
                try legacy.remove(sourceID: original)
            }
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(files == ["linked-findings.sqlite"])
        }
        let bank = try open(day: 92)
        let session = try client(bank)
        #expect(try session.evidence(id: claim).text == "References")
        try bank.remove(sourceID: original)
        #expect(throws: FindingError.unavailable) { try session.evidence(id: claim) }
        #expect(try session.changes().items.first?.deleted == true)
    }

    @Test func expiredObservationStillWithdrawsEveryLinkedManifestAfterRestart() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let expired: String
        let survivor: String
        let manifests: [String]
        let ids: [String]
        let cursor: String
        let sourceCursor: String
        do {
            let bank = try open()
            let session = try client(bank)
            expired = try bank.register(
                project: "red",
                text: "Temporary",
                expires: Date(timeIntervalSince1970: 90 * 86_400)
            )
            survivor = try bank.register(
                project: "red",
                text: "Independent",
                expires: .distantFuture
            )
            manifests = try [[survivor, expired], [expired]].map {
                try bank.registerManifest(project: "red", text: "References", observationIDs: $0)
            }
            ids = try [manifests[0], manifests[0], manifests[1]].enumerated().map { index, source in
                try session.contribute(
                    requestID: "write-\(index)",
                    sourceID: source,
                    text: "Summary \(index)"
                ).id
            }
            cursor = try #require(try session.changes().cursor)
            sourceCursor = try session.sourceChanges(limit: 10).cursor
        }
        let afterExpiry: String
        do {
            let bank = try open(day: 91)
            let session = try client(bank)
            let changes = try session.sourceChanges(cursor: sourceCursor)
            #expect(changes.items.map(\.sourceID) == [expired])
            #expect(changes.items.first?.deleted == true)
            afterExpiry = changes.cursor
            #expect(try session.changes(cursor: cursor).items.isEmpty)
            for id in ids { #expect(try session.evidence(id: id).text == "References") }
            #expect(throws: FindingError.unavailable) {
                try bank.registerManifest(project: "red", text: "Late", observationIDs: [expired])
            }
            try bank.remove(sourceID: expired)
            try bank.remove(sourceID: expired)
        }
        let bank = try open(day: 92)
        let session = try client(bank)
        let sources = try session.sourceChanges(cursor: afterExpiry, limit: 10)
        #expect(Set(sources.items.map(\.sourceID)) == Set(manifests))
        #expect(
            sources.items.allSatisfy { $0.deleted && $0.preview == nil && $0.sourceKind == nil }
        )
        let removed = try session.changes(cursor: cursor)
        #expect(removed.items.count == 3 && Set(removed.items.map(\.id)) == Set(ids))
        #expect(removed.items.allSatisfy { $0.deleted && $0.revision == 2 && $0.sourceID == nil })
        #expect(try session.sourceEvidence(sourceID: survivor).text == "Independent")
        #expect(throws: FindingError.unavailable) {
            try session.contribute(requestID: "write-0", sourceID: manifests[0], text: "Summary 0")
        }
        #expect(throws: FindingError.unavailable) {
            try session.correct(requestID: "late", id: ids[0], revision: 1, text: "Late")
        }
        #expect(try session.search(query: "Summary").items.isEmpty)
    }

    @Test func invalidLinksLeaveNoManifestOrFeedEntry() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let bank = try open()
        let session = try client(bank)
        let raw = try bank.register(project: "red", text: "Raw", expires: .distantFuture)
        let other = try bank.register(project: "blue", text: "Foreign", expires: .distantFuture)
        let decision = try bank.register(
            project: "red",
            text: "Decision",
            expires: .distantFuture,
            kind: .userDecision
        )
        let manifest = try bank.registerManifest(
            project: "red",
            text: "Valid",
            observationIDs: [raw]
        )
        let cursor = try session.sourceChanges(limit: 10).cursor
        for id in [other, decision, manifest, UUID().uuidString] {
            #expect(throws: FindingError.unavailable) {
                try bank.registerManifest(
                    project: "red",
                    text: "Rejected",
                    observationIDs: [raw, id]
                )
            }
        }
        let over = (0..<65).map { _ in UUID().uuidString }
        for ids in [[], [raw, raw], ["bad"], over] {
            #expect(throws: FindingError.invalid) {
                try bank.registerManifest(project: "red", text: "Rejected", observationIDs: ids)
            }
        }
        #expect(throws: FindingError.unavailable) {
            try bank.replace(sourceID: manifest, text: "Detached", expires: .distantFuture)
        }
        #expect(try session.sourceChanges(cursor: cursor).items.isEmpty)
        let foreign = try client(bank, project: "blue")
        #expect(try foreign.sourceChanges().items.map(\.sourceID) == [other])
        try bank.remove(sourceID: other)
        #expect(try session.sourceEvidence(sourceID: manifest).text == "Valid")
    }

    @Test func replacingOneObservationWithdrawsOnlyItsDependentsOrRollsBack() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let bank = try open()
        let session = try client(bank)
        let a = try bank.register(project: "red", text: "A", expires: .distantFuture)
        let b = try bank.register(project: "red", text: "B", expires: .distantFuture)
        let both = try bank.registerManifest(project: "red", text: "Both", observationIDs: [a, b])
        let one = try bank.registerManifest(project: "red", text: "One", observationIDs: [a])
        let claim = try session.contribute(requestID: "one", sourceID: both, text: "Summary")
        let cursor = try session.sourceChanges(limit: 10).cursor
        #expect(throws: FindingError.invalid) {
            try bank.replace(sourceID: b, text: "Invalid", expires: .distantPast)
        }
        #expect(try session.sourceChanges(cursor: cursor).items.isEmpty)
        #expect(try session.evidence(id: claim.id).text == "Both")
        let replacement = try bank.replace(sourceID: b, text: "New", expires: .distantFuture)
        #expect(try session.sourceEvidence(sourceID: replacement).text == "New")
        #expect(try session.sourceEvidence(sourceID: one).text == "One")
        #expect(throws: FindingError.unavailable) { try session.evidence(id: claim.id) }
        #expect(try session.changes().items.first?.deleted == true)
        #expect(throws: FindingError.unavailable) {
            try bank.registerManifest(project: "red", text: "Stale", observationIDs: [b])
        }
    }
}
