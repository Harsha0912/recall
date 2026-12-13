import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let sharedMarker = "vornaskelpitude"
private let onlyFirstMarker = "glimbertoskaw"
private let model = "test-model"

private func page(_ marker: String, clock: String) -> String {
    let body = (0..<40).map { "paragraph \($0) about the quarterly plan and the lunar launch" }
    return (["Edited \(clock)", "\(marker) heading"] + body).joined(separator: "\n")
}

private func scalar(_ database: RecallDatabase, _ sql: String) throws -> Int {
    try database.database.locked {
        let statement = try database.database.prepare(sql)
        return try statement.step() ? statement.int(at: 0) : 0
    }
}

private func checkIndex(_ database: RecallDatabase) throws {
    try database.database.locked {
        try database.database.execute(
            "INSERT INTO moments_fts(moments_fts, rank) VALUES ('integrity-check', 1)"
        )
    }
}

@Test func nearDuplicateMomentsShareTheirTextBlocks() throws {
    let database = try TempDatabase().openDatabase()
    let first = makeMoment(page(sharedMarker, clock: "10:41"), at: 1_800_000_000)
    let second = makeMoment(page(sharedMarker, clock: "10:42"), app: "Pages", at: 1_800_000_060)

    try database.moments.insert(first)
    let blocksForOne = try scalar(database, "SELECT count(*) FROM text_blocks")
    try database.moments.insert(second)

    #expect(try scalar(database, "SELECT count(*) FROM text_blocks") <= blocksForOne + 1)
    let stored = try database.moments.moments(from: .distantPast, to: .distantFuture)
    #expect(stored.map(\.text) == [first.text, second.text])
    let hits = try database.moments.search("lunar launch")
    #expect(Set(hits.map(\.moment.timestamp)) == [first.timestamp, second.timestamp])
    #expect(Set(hits.map(\.moment.appName)) == ["Notes", "Pages"])
    #expect(try scalar(database, "SELECT count(*) FROM moments WHERE text != ''") == 0)
    try checkIndex(database)
}

@Test func deletingOneMomentKeepsTheTextAnotherMomentStillNeeds() throws {
    let database = try TempDatabase().openDatabase()
    let first = makeMoment(
        page(sharedMarker, clock: "10:41") + "\n\(onlyFirstMarker)",
        at: 1_800_000_000
    )
    let second = makeMoment(page(sharedMarker, clock: "10:42"), at: 1_800_000_060)
    try database.moments.insert(first)
    try database.moments.insert(second)

    let deleted = try database.deleteRecords(
        from: first.timestamp.addingTimeInterval(-1),
        to: first.timestamp.addingTimeInterval(1)
    )

    #expect(deleted.moments == 1)
    #expect(try database.moments.search(onlyFirstMarker).isEmpty)
    let left = try database.moments.search(sharedMarker)
    #expect(left.map(\.moment) == [second])
    #expect(try database.moments.search("paragraph 39").map(\.moment.id) == [second.id])
    try checkIndex(database)
}

@Test func deletingTheLastMomentRemovesItsTextFromTheIndexTheVectorsAndEveryPage() throws {
    let folder = try makeTemporaryFolder("shared-delete")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keyStore = InMemoryKeyStore()
    let database = try RecallDatabase.open(in: folder, keyStore: keyStore)
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    let scanner = PageScanner(key: try #require(try keyStore.readKey()))
    let kept = makeMoment("an unrelated kept note about tea", at: 1_700_000_000)
    try database.moments.insert(kept)
    let start = 1_800_000_000.0
    for minute in 0..<3 {
        try database.moments.insert(
            makeMoment(
                page(sharedMarker, clock: "10:4\(minute)"),
                at: start + Double(minute) * 60
            )
        )
    }
    let sharedKey = EmbeddingStore.chunkKey(model: model, text: sharedMarker)
    for pending in try database.embeddings.pendingMoments(
        model: model,
        settledBefore: .distantFuture,
        limit: 10
    ) where pending.moment.text.contains(sharedMarker) {
        let saved = try database.embeddings.save(
            [ChunkVector(key: sharedKey, vector: [0.4271, 0.1, 0.2])],
            for: pending,
            model: model
        )
        #expect(saved)
    }
    #expect(try scalar(database, "SELECT count(*) FROM embedding_vectors") == 1)
    let before = try scanner.pagesContaining(sharedMarker, databaseURL: url)
    #expect(before.database + before.wal > 0)

    _ = try database.deleteRecords(from: Date(timeIntervalSince1970: start - 1), to: .distantFuture)

    #expect(try database.moments.search(sharedMarker).isEmpty)
    #expect(try scalar(database, "SELECT count(*) FROM embedding_vectors") == 0)
    #expect(try scalar(database, "SELECT count(*) FROM moment_blocks") > 0)
    #expect(try database.moments.moments(from: .distantPast, to: .distantFuture) == [kept])
    let after = try scanner.pagesContaining(sharedMarker, databaseURL: url)
    #expect(after.database == 0, "the shared text is still in recall.db")
    #expect(after.wal == 0, "the shared text is still in recall.db-wal")
    try checkIndex(database)
}

@Test func sharedVectorStaysWhileAnyMomentUsesItAndGoesWithTheLast() throws {
    let database = try TempDatabase().openDatabase()
    let first = makeMoment("same window text", at: 1_800_000_000)
    let second = makeMoment("same window text", at: 1_800_000_100)
    try database.moments.insert(first)
    try database.moments.insert(second)
    let key = EmbeddingStore.chunkKey(model: model, text: "Notes | Untitled\nsame window text")
    let pending = try database.embeddings.pendingMoments(
        model: model,
        settledBefore: .distantFuture,
        limit: 10
    )
    #expect(try database.embeddings.storedChunkKeys([key]).isEmpty)
    let store = database.embeddings
    #expect(try store.save([ChunkVector(key: key, vector: [1, 0])], for: pending[0], model: model))
    #expect(try database.embeddings.storedChunkKeys([key]) == [key])
    #expect(try store.save([ChunkVector(key: key, vector: nil)], for: pending[1], model: model))
    #expect(try scalar(database, "SELECT count(*) FROM embedding_vectors") == 1)
    #expect(try database.tableLines().contains("screen vectors, links  1  2"))

    _ = try database.moments.delete(
        from: second.timestamp,
        to: second.timestamp.addingTimeInterval(1)
    )
    var found: [Int64] = []
    try database.embeddings.forEachMomentVector(model: model, filter: VectorFilter()) {
        found.append($0.ownerID)
        #expect($0.vector.count == 2)
    }
    #expect(found.count == 1)
    #expect(try scalar(database, "SELECT count(*) FROM embedding_vectors") == 1)
    #expect(try database.tableLines().contains("screen vectors, links  1  1"))

    _ = try database.embeddings.deleteVectors(notFrom: "another-model")
    #expect(try scalar(database, "SELECT count(*) FROM embedding_vectors") == 0)
    #expect(try database.tableLines().contains("screen vectors, links  0  0"))
}

@Test func savingAReferenceToAVectorThatIsGoneFailsWithoutWriting() throws {
    let database = try TempDatabase().openDatabase()
    try database.moments.insert(makeMoment("lonely text"))
    let pending = try #require(
        try database.embeddings.pendingMoments(
            model: model,
            settledBefore: .distantFuture,
            limit: 1
        ).first
    )
    let missing = EmbeddingStore.chunkKey(model: model, text: "never stored")

    let saved = try database.embeddings.save(
        [ChunkVector(key: missing, vector: nil)],
        for: pending,
        model: model
    )
    #expect(!saved)
    #expect(try database.embeddings.vectorCount() == 0)
}

@Test func updatingAMomentKeepsBlocksAnotherMomentUsesAndDropsItsOwnVectors() throws {
    let database = try TempDatabase().openDatabase()
    let first = makeMoment(page(sharedMarker, clock: "10:41"), at: 1_800_000_000)
    var second = makeMoment(page(sharedMarker, clock: "10:42"), at: 1_800_000_060)
    try database.moments.insert(first)
    try database.moments.insert(second)
    let pending = try database.embeddings.pendingMoments(
        model: model,
        settledBefore: .distantFuture,
        limit: 10
    )
    for row in pending {
        _ = try database.embeddings.save([[1, 0]], for: row, model: model)
    }

    second.text = page(sharedMarker, clock: "10:42") + "\nand one more line \(onlyFirstMarker)"
    second.updatedAt = second.timestamp.addingTimeInterval(5)
    try database.moments.update(second)

    let stored = try database.moments.moments(from: .distantPast, to: .distantFuture)
    #expect(stored.map(\.text) == [first.text, second.text])
    #expect(try database.moments.search(onlyFirstMarker).map(\.moment.id) == [second.id])
    #expect(try database.embeddings.vectorCount() == 1)
    #expect(
        try scalar(
            database,
            "SELECT count(*) FROM text_blocks WHERE id NOT IN (SELECT block_id FROM moment_blocks)"
        ) == 0
    )
    try checkIndex(database)
}

@Test func versionFourFileUpgradesInPlaceAndOldAndNewMomentsLiveTogether() throws {
    let temp = try TempDatabase()
    let key = try temp.keyStore.loadOrCreateKey()
    let connection = try Database(url: temp.url, key: key)
    try Schema.migrate(connection, steps: Array(Schema.migrations.prefix(4)))
    try connection.execute(
        """
        INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, text, source)
        VALUES ('6F9619FF-8B86-D011-B42D-00C04FC964FF', 1000, 'Notes', 'com.apple.Notes',
                'Old', 'written by version four about \(sharedMarker)', 'accessibility');
        INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector)
        VALUES (1, '\(model)', 0, x'003C0000');
        """
    )
    #expect(try Schema.version(of: connection) == 4)

    let upgraded = try temp.openDatabase()

    #expect(try upgraded.schemaVersion() == Schema.latestVersion)
    let old = try #require(try upgraded.moments.search(sharedMarker).first)
    #expect(old.moment.text == "written by version four about \(sharedMarker)")
    var vectors: [[Float]] = []
    try upgraded.embeddings.forEachMomentVector(model: model, filter: VectorFilter()) {
        vectors.append($0.vector)
    }
    #expect(vectors == [[1, 0]])
    let fresh = makeMoment("new moment about \(sharedMarker)", at: 2_000)
    try upgraded.moments.insert(fresh)
    #expect(try upgraded.moments.search(sharedMarker).count == 2)
    try checkIndex(upgraded)

    _ = try upgraded.moments.delete(from: .distantPast, to: Date(timeIntervalSince1970: 1_500))
    #expect(try upgraded.moments.search(sharedMarker).map(\.moment) == [fresh])
    #expect(try upgraded.embeddings.vectorCount() == 0)
    try checkIndex(upgraded)
}

@Test func versionFiveFileWithTheEmbeddingQueueUpgradesAndATextChangeReopensTheQueue() throws {
    let temp = try TempDatabase()
    let key = try temp.keyStore.loadOrCreateKey()
    let connection = try Database(url: temp.url, key: key)
    try Schema.migrate(connection, steps: Array(Schema.migrations.prefix(5)))
    try connection.execute(
        """
        INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, text, source)
        VALUES ('6F9619FF-8B86-D011-B42D-00C04FC964FF', 1000, 'Notes', 'com.apple.Notes',
                'Old', 'written by version five about \(sharedMarker)', 'accessibility');
        INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector)
        VALUES (1, '\(model)', 0, x'003C0000');
        """
    )
    #expect(try Schema.version(of: connection) == 5)

    let upgraded = try temp.openDatabase()

    #expect(try upgraded.schemaVersion() == Schema.latestVersion)
    let old = try #require(try upgraded.moments.search(sharedMarker).first)
    #expect(old.moment.text == "written by version five about \(sharedMarker)")
    #expect(try upgraded.embeddings.vectorCount() == 1)
    let before = try upgraded.embeddings.watermark(model: model, from: nil)
    #expect(before.momentRowID == 1)

    var changed = old.moment
    changed.text = "rewritten after the upgrade about \(sharedMarker)"
    changed.updatedAt = Date(timeIntervalSince1970: 1_100)
    try upgraded.moments.update(changed)

    let after = try upgraded.embeddings.watermark(model: model, from: before)
    #expect(after.generation > before.generation)
    #expect(after.momentRowID == 0)
    try checkIndex(upgraded)
}

@Test func vacuumKeepsSharedTextAndSearchWhole() throws {
    let database = try TempDatabase().openDatabase()
    for minute in 0..<4 {
        try database.moments.insert(
            makeMoment(
                page(sharedMarker, clock: "10:4\(minute)"),
                at: 1_800_000_000 + Double(minute) * 60
            )
        )
    }
    _ = try database.moments.delete(
        from: .distantPast,
        to: Date(timeIntervalSince1970: 1_800_000_030)
    )

    try database.database.locked { try database.database.execute("VACUUM") }

    let left = try database.moments.moments(from: .distantPast, to: .distantFuture)
    #expect(left.count == 3)
    #expect(left.map(\.text) == (1..<4).map { page(sharedMarker, clock: "10:4\($0)") })
    #expect(try database.moments.search(sharedMarker).count == 3)
    try checkIndex(database)
}

@Test func blocksJoinBackToTheExactText() {
    let samples = [
        "",
        "one line",
        "line one\nline two\r\nline three\n",
        String(repeating: "naïve café ☕️ ", count: 400),
        (0..<300).map { "row \($0) with some words" }.joined(separator: "\n"),
        String(repeating: "x", count: 5_000),
    ]
    for sample in samples {
        let blocks = TextBlocks.storage.split(sample)
        #expect(blocks.joined() == sample)
        #expect(blocks.allSatisfy { $0.utf8.count <= TextBlocks.storage.maximum })
    }
}

@Test func editingOneLineChangesOnlyTheBlocksAroundIt() {
    let lines = (0..<400).map { "message \($0) from the chat window about lunch" }
    let before = Set(TextBlocks.storage.split(lines.joined(separator: "\n")))
    var edited = lines
    edited[200] = "message 200 was edited to say something new"
    edited.removeFirst()
    edited.append("message 400 arrives at the bottom")
    let after = TextBlocks.storage.split(edited.joined(separator: "\n"))

    let fresh = after.filter { !before.contains($0) }
    #expect(fresh.count <= 4)
    #expect(after.count > 20)
}

@Test func touchingAnOldInlineMomentWithTheSameTextKeepsItsVectors() throws {
    let temp = try TempDatabase()
    let key = try temp.keyStore.loadOrCreateKey()
    let id = UUID()
    do {
        let connection = try Database(url: temp.url, key: key)
        try Schema.migrate(connection, steps: Array(Schema.migrations.prefix(4)))
        try connection.execute(
            """
            INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, text, source)
            VALUES ('\(id.uuidString)', 1000, 'Notes', 'com.apple.Notes', 'Old',
                    'an inline note about \(sharedMarker)', 'accessibility');
            INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector)
            VALUES (1, '\(model)', 0, x'003C0000');
            """
        )
    }
    let database = try temp.openDatabase()
    var same = try #require(
        try database.moments.moments(from: .distantPast, to: .distantFuture).first
    )
    #expect(same.id == id)

    same.updatedAt = Date(timeIntervalSince1970: 1_060)
    try database.moments.update(same)

    #expect(try database.embeddings.vectorCount() == 1)
    #expect(try database.moments.search(sharedMarker).map(\.moment.text) == [same.text])
    try checkIndex(database)

    var retitled = same
    retitled.windowTitle = "New title"
    try database.moments.update(retitled)
    #expect(try database.embeddings.vectorCount() == 0)
}

@Test func changingTheTextOfAnOldInlineMomentDropsItsVectors() throws {
    let temp = try TempDatabase()
    let key = try temp.keyStore.loadOrCreateKey()
    do {
        let connection = try Database(url: temp.url, key: key)
        try Schema.migrate(connection, steps: Array(Schema.migrations.prefix(4)))
        try connection.execute(
            """
            INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, text, source)
            VALUES ('\(UUID().uuidString)', 1000, 'Notes', 'com.apple.Notes', 'Old',
                    'an inline note', 'accessibility');
            INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector)
            VALUES (1, '\(model)', 0, x'003C0000');
            """
        )
    }
    let database = try temp.openDatabase()
    var grown = try #require(
        try database.moments.moments(from: .distantPast, to: .distantFuture).first
    )

    grown.text += " that grew about \(sharedMarker)"
    try database.moments.update(grown)

    #expect(try database.embeddings.vectorCount() == 0)
    #expect(try database.moments.search(sharedMarker).count == 1)
}

@Test func aVersionFiveFileThatAlreadySharesTextGetsTheEmbeddingQueueInstead() throws {
    let temp = try TempDatabase()
    let key = try temp.keyStore.loadOrCreateKey()
    let connection = try Database(url: temp.url, key: key)
    let earlierBuild = Array(Schema.migrations.prefix(4)) + [Schema.sharedText]
    try Schema.migrate(connection, steps: earlierBuild)
    #expect(try Schema.version(of: connection) == 5)
    #expect(try Schema.hasTable("text_blocks", in: connection))
    #expect(try !Schema.hasTable("embedding_queue", in: connection))

    let upgraded = try temp.openDatabase()

    #expect(try upgraded.schemaVersion() == Schema.latestVersion)
    let moment = makeMoment("written after the repair about \(sharedMarker)", at: 2_000)
    try upgraded.moments.insert(moment)
    #expect(try upgraded.moments.search(sharedMarker).map(\.moment) == [moment])
    let before = try upgraded.embeddings.watermark(model: model, from: nil)
    _ = try upgraded.moments.delete(from: .distantPast, to: .distantFuture)
    let after = try upgraded.embeddings.watermark(model: model, from: before)
    #expect(after.generation > before.generation)
    try checkIndex(upgraded)
}

@Test func editingGrowingAndShrinkingAMomentKeepsItsTextExactAndNoUnusedBlocks() throws {
    let database = try TempDatabase().openDatabase()
    var moment = makeMoment(page(sharedMarker, clock: "10:41"), at: 1_800_000_000)
    try database.moments.insert(moment)
    let edits = [
        page(sharedMarker, clock: "10:41") + "\na new reply \(onlyFirstMarker)",
        page(sharedMarker, clock: "10:42") + "\na new reply \(onlyFirstMarker)",
        "Edited 10:43\nshort now",
        page(sharedMarker, clock: "10:44"),
    ]
    for (step, text) in edits.enumerated() {
        moment.text = text
        moment.updatedAt = moment.timestamp.addingTimeInterval(Double(step + 1))
        try database.moments.update(moment)

        let stored = try database.moments.moments(from: .distantPast, to: .distantFuture)
        #expect(stored.map(\.text) == [text])
        let unused =
            "SELECT count(*) FROM text_blocks WHERE id NOT IN (SELECT block_id FROM moment_blocks)"
        #expect(try scalar(database, unused) == 0)
        try checkIndex(database)
    }
    #expect(try database.moments.search(onlyFirstMarker).isEmpty)
}
