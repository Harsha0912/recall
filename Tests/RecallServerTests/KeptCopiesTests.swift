import Foundation
import RecallCore
import RecallEmbeddings
import RecallTestSupport
import Testing

@testable import RecallKit
@testable import RecallServer
@testable import RecallStorage

private struct Copies {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-kept-copies-\(UUID().uuidString)")
    let database: RecallDatabase
    let engine = HashingEmbeddingEngine()
    let keys = InMemoryKeyStore()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let vectors: KeptVectors
    let search: ServiceSearch

    init(vectors: KeptVectors = KeptVectors(isMemoryShort: { false })) async throws {
        database = try RecallDatabase.open(in: folder, keyStore: keys)
        self.vectors = vectors
        search = ServiceSearch(
            database: database,
            engine: engine,
            unavailableReason: { "Off." },
            keptVectors: vectors
        )
        for index in 0..<30 {
            try add("old ledger page \(index)", app: "Notes", daysAgo: 100 + Double(index))
            try add("vault ledger page \(index)", app: "Vault", daysAgo: 20 + Double(index))
            try add("new ledger page \(index)", app: "Notes", daysAgo: Double(index) / 3_000)
        }
        try await index()
    }

    func add(_ text: String, app: String, daysAgo days: Double) throws {
        let time = now.addingTimeInterval(-days * 86_400)
        try database.moments.insert(
            Moment(
                timestamp: time,
                appName: app,
                bundleID: "com.example.\(app)",
                windowTitle: app,
                text: text,
                source: .accessibility
            )
        )
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: time,
                endedAt: time.addingTimeInterval(1),
                text: "said \(text)"
            )
        )
    }

    func index() async throws {
        let later = now.addingTimeInterval(86_400)
        _ = try await EmbeddingIndexer(database: database, engine: engine, battery: .never)
            .indexAll(now: { later })
    }

    func found(_ search: (any SearchProviding)? = nil) async throws -> [String] {
        try await (search ?? self.search).search(
            SearchRequest(query: "ledger page", mode: .meaning, limit: 200)
        ).results.map(\.snippet)
    }

    func plain() async throws -> [String] {
        try await found(
            ServiceSearch(
                database: database,
                engine: engine,
                unavailableReason: { "Off." },
                keptVectors: nil
            )
        )
    }

    func clean() { try? FileManager.default.removeItem(at: folder) }
}

private enum Removal: CaseIterable {
    case range, recent, cleanup, fullDisk, moments, speech

    func run(_ copies: Copies) throws {
        let media = MediaFolder(dataDirectory: copies.folder)
        let old = copies.now.addingTimeInterval(-60 * 86_400)
        switch self {
        case .range:
            _ = try copies.database.deleteRecords(from: .distantPast, to: old)
        case .recent:
            _ = try RecentDeleter(database: copies.database, mediaFolder: media)
                .deleteLast(minutes: 60, now: copies.now)
        case .cleanup:
            _ = try RetentionJob(
                database: copies.database,
                mediaFolder: media,
                policy: RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 60)
            ).run(now: copies.now)
        case .fullDisk:
            func budget(_ bytes: Int64) -> StorageBudget {
                StorageBudget(
                    database: copies.database,
                    mediaFolder: media,
                    budget: bytes,
                    deletesOldText: true
                )
            }
            _ = budget(.max).enforce(now: copies.now)
            let sizes = try budget(1).plan(now: copies.now).sizes
            let report = budget(sizes.total - (sizes.text + sizes.vectors) / 3)
                .enforce(now: copies.now)
            #expect(report.errors.isEmpty)
            #expect(report.textRecords > 0)
        case .moments:
            _ = try copies.database.moments.delete(from: .distantPast, to: old)
        case .speech:
            _ = try copies.database.transcripts.delete(from: .distantPast, to: old)
        }
    }

    func isGone(_ text: String) -> Bool {
        switch self {
        case .range, .cleanup: text.contains("old")
        case .fullDisk: text.contains("old ledger page 29")
        case .recent: text.contains("new")
        case .moments: text.contains("old") && !text.contains("said")
        case .speech: text.contains("said old")
        }
    }
}

@Test(arguments: Removal.allCases)
private func aSearchRightAfterADeleteLeavesItOut(_ removal: Removal) async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    let before = try await copies.found()
    #expect(before.contains { removal.isGone($0) })
    #expect(!copies.vectors.isEmpty)

    try removal.run(copies)
    let after = try await copies.found()

    #expect(!after.isEmpty)
    #expect(!after.contains { removal.isGone($0) })
    #expect(try await copies.plain() == after)
}

@Test func aDeleteDuringASearchThrowsItsCopiesAway() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    _ = try await copies.found()
    let store = copies.database.embeddings

    let answer = try copies.vectors.use(
        .moment,
        model: copies.engine.modelID,
        dimensions: copies.engine.dimensions,
        in: store
    ) { _ in
        _ = try copies.database.deleteRecords(from: .distantPast, to: .distantFuture)
        return 1
    }

    #expect(answer == nil)
    #expect(copies.vectors.isEmpty)
    #expect(try await copies.found().isEmpty)
}

@Test func hidingAnAppLeavesItOutWhileTheCopiesStillHoldIt() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    #expect(try await copies.found().contains { $0.contains("vault") })
    #expect(!copies.vectors.isEmpty)
    let hidden = copies.database.hiding(ShareFilter(bundleIDs: ["com.example.Vault"], hosts: []))

    let shared = try await copies.found(copies.search.reading(hidden))
    let sameCopies = try await copies.found(
        ServiceSearch(
            database: hidden,
            engine: copies.engine,
            unavailableReason: { "Off." },
            keptVectors: copies.vectors
        )
    )

    #expect(shared.contains { $0.contains("new") })
    #expect(!shared.contains { $0.contains("vault") && !$0.contains("said") })
    #expect(sameCopies == shared)
}

@Test func aSearchWithHideRulesNeverFillsTheCopies() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    let hidden = copies.database.hiding(ShareFilter(bundleIDs: ["com.example.Vault"], hosts: []))
    let search = ServiceSearch(
        database: hidden,
        engine: copies.engine,
        unavailableReason: { "Off." },
        keptVectors: copies.vectors
    )
    for limit in [1, 20, 100, 200] {
        let request = SearchRequest(query: "ledger page", mode: .meaning, limit: limit)
        #expect(try await !search.search(request).results.isEmpty)
        #expect(copies.vectors.isEmpty)
    }
    _ = try await copies.found()
    #expect(!copies.vectors.isEmpty)
}

@Test func lockingOrQuittingDropsTheCopiesUntilRecallIsBack() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    let open = try await copies.found()
    #expect(!copies.vectors.isEmpty)
    #expect(!copies.search.repeatedLines.isEmpty)

    copies.search.setKeepsCopies(false)
    #expect(copies.vectors.isEmpty)
    #expect(copies.search.repeatedLines.isEmpty)
    #expect(try await copies.found() == open)
    #expect(copies.vectors.isEmpty)
    #expect(copies.search.repeatedLines.isEmpty)

    copies.search.setKeepsCopies(true)
    #expect(try await copies.found() == open)
    #expect(!copies.vectors.isEmpty)
}

@Test func lockingDuringASearchLeavesNoCopiesBehind() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    _ = try await copies.found()

    _ = try copies.vectors.use(
        .moment,
        model: copies.engine.modelID,
        dimensions: copies.engine.dimensions,
        in: copies.database.embeddings
    ) { _ in copies.search.setKeepsCopies(false) }

    #expect(copies.vectors.isEmpty)
}

@Test func onceRecallIsQuittingNoCopiesAreKeptAgain() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    let open = try await copies.found()
    #expect(!copies.vectors.isEmpty)

    copies.search.endCopies()
    #expect(copies.vectors.isEmpty)
    copies.search.setKeepsCopies(true)

    #expect(try await copies.found() == open)
    #expect(copies.vectors.isEmpty)
    #expect(copies.search.repeatedLines.isEmpty)
}

@Test func linesReadBeforeADeleteAreNotRememberedAfterIt() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    let shown = try copies.database.moments.search("ledger").map(\.moment)
    try #require(!shown.isEmpty)
    let lines = RepeatedLines()

    _ = try lines.byApp(for: shown, in: copies.database) { lines.forget() }
    #expect(lines.isEmpty)

    _ = try lines.byApp(for: shown, in: copies.database)
    #expect(!lines.isEmpty)
}

@Test func forgettingDropsTheRememberedLinesToo() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    _ = try await copies.found()
    #expect(!copies.search.repeatedLines.isEmpty)

    copies.search.forgetCopies()

    #expect(copies.vectors.isEmpty)
    #expect(copies.search.repeatedLines.isEmpty)
}

@Test func rowsThatArriveLaterNeverPushTheCopiesPastTheLimit() async throws {
    let measured = try await Copies()
    defer { measured.clean() }
    _ = try await measured.found()
    let first = measured.vectors.heldBytes
    #expect(first > 0)

    let tight = try await Copies(
        vectors: KeptVectors(mostBytes: first, isMemoryShort: { false })
    )
    defer { tight.clean() }
    _ = try await tight.found()
    #expect(tight.vectors.heldBytes == first)

    for copies in [measured, tight] {
        for index in 0..<KeptTable.spare + 50 {
            try copies.add("later ledger page \(index)", app: "Notes", daysAgo: 40)
        }
        try await copies.index()
        let found = try await copies.found()
        #expect(try await copies.plain() == found)
        #expect(copies.vectors.heldBytes <= copies.vectors.mostBytes)
    }
    #expect(measured.vectors.heldBytes > first)
}

@Test func aDeleteByAnotherProcessIsNoticed() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    _ = try await copies.found()
    #expect(!copies.vectors.isEmpty)
    let other = try RecallDatabase.open(in: copies.folder, keyStore: copies.keys)

    _ = try other.deleteRecords(from: .distantPast, to: copies.now.addingTimeInterval(-86_400))
    let found = try await copies.found()

    #expect(!found.isEmpty)
    #expect(!found.contains { $0.contains("old") || $0.contains("vault") })
    #expect(try await copies.plain() == found)
}

@Test func recallsOwnWindowsStayOutOfASearchOverTheCopies() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    for index in 0..<40 {
        try copies.database.moments.insert(
            Moment(
                timestamp: copies.now.addingTimeInterval(Double(index)),
                appName: "Recall",
                bundleID: OwnApp.bundleID,
                windowTitle: "Quick Search",
                text: "ledger page",
                source: .accessibility
            )
        )
    }
    try await copies.index()
    for limit in [1, 5, 20, 200] {
        let request = SearchRequest(query: "ledger page", mode: .meaning, limit: limit)
        let found = try await copies.search.search(request).results.map(\.snippet)
        #expect(!found.isEmpty)
        #expect(!found.contains("ledger page"))
    }
    #expect(!copies.vectors.isEmpty)
    #expect(try await copies.plain() == copies.found())
}

@Test func aMacShortOfMemoryKeepsNoCopies() async throws {
    let short = Flag()
    let copies = try await Copies(vectors: KeptVectors(isMemoryShort: { short.isSet }))
    defer { copies.clean() }
    let roomy = try await copies.found()
    #expect(!copies.vectors.isEmpty)

    short.set()

    #expect(try await copies.found() == roomy)
    #expect(copies.vectors.isEmpty)
}

@Test func theBiggerModelIsNeverKept() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-kept-copies-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let vectors = KeptVectors(isMemoryShort: { false })
    for (size, isKept) in [(384, false), (256, true)] {
        let answer = try vectors.use(
            .moment,
            model: "any",
            dimensions: size,
            in: database.embeddings
        ) { _ in 1 }
        #expect((answer != nil) == isKept)
        #expect(vectors.isEmpty != isKept)
    }
}

@Test func hidingASiteLeavesItOutWhileTheCopiesStillHoldIt() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    try copies.database.moments.insert(
        Moment(
            timestamp: copies.now,
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "Bank",
            url: "https://www.bank.example/statement",
            text: "bank ledger page",
            source: .accessibility
        )
    )
    try await copies.index()
    #expect(try await copies.found().contains { $0.contains("bank") })
    #expect(!copies.vectors.isEmpty)
    let hidden = copies.database.hiding(ShareFilter(bundleIDs: [], hosts: ["bank.example"]))

    let shared = try await copies.found(copies.search.reading(hidden))

    #expect(!shared.isEmpty)
    #expect(!shared.contains { $0.contains("bank") })
}

@Test func copiesGoAwayByThemselves() async throws {
    let copies = try await Copies(vectors: KeptVectors(keepFor: 0.1, isMemoryShort: { false }))
    defer { copies.clean() }
    _ = try await copies.found()
    for _ in 0..<100 where !copies.vectors.isEmpty {
        try await Task.sleep(for: .milliseconds(100))
    }
    #expect(copies.vectors.isEmpty)
}

@Test func rewritingTheDatabaseFileStartsTheCopiesAgain() async throws {
    let copies = try await Copies()
    defer { copies.clean() }
    _ = try copies.database.deleteRecords(
        from: .distantPast,
        to: copies.now.addingTimeInterval(-60 * 86_400)
    )
    _ = try await copies.found()
    let before = try copies.database.embeddings.stamp()

    try copies.database.database.execute("VACUUM")

    #expect(try copies.database.embeddings.stamp() != before)
    try copies.add("latest ledger page", app: "Notes", daysAgo: 0)
    try await copies.index()
    let found = try await copies.found()
    #expect(found.contains { $0.contains("latest") })
    #expect(try await copies.plain() == found)
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
