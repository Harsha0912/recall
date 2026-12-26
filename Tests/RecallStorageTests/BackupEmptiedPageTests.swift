import CryptoKit
import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let day = backupDay
private let words = ["quillonvexatrope", "zembrathuliquor", "vornaplexidune"]
private let marker = (0..<256).map { Float($0 % 7) / 8 + 0.0625 }

private func at(_ seconds: Double) -> Date { day.addingTimeInterval(seconds) }

private func longPage(from start: Double = 1_000, to end: Double? = 1_100) -> Moment {
    Moment(
        timestamp: at(start),
        appName: "Notes",
        bundleID: "com.example.notes",
        windowTitle: "Plan \(words[1])",
        url: "https://\(words[2]).example/page",
        text: "harbor \(words[0]) and more\nsecond line\nthird line",
        source: .accessibility,
        updatedAt: end.map(at)
    )
}

private func film(_ name: String, _ seconds: [Double], in database: RecallDatabase) throws {
    _ = try database.insertVideo(
        VideoSegment(
            displayID: 1,
            file: "media/video/day/\(name).mp4.enc",
            startedAt: at(seconds[0]),
            endedAt: at((seconds.last ?? seconds[0]) + 1),
            bytes: 10,
            width: 64,
            height: 36
        ),
        frames: seconds.map {
            PendingFrame(
                capturedAt: at($0),
                offsetMilliseconds: Int(($0 - seconds[0]) * 1_000)
            )
        }
    )
}

private func number(_ sql: String, in database: RecallDatabase) throws -> Int {
    let statement = try database.database.prepare(sql)
    return try statement.step() ? statement.int(at: 0) : 0
}

private func saveVector(for page: Moment, in database: RecallDatabase) throws {
    let pending = try database.embeddings.pendingMoments(
        model: "test-model",
        settledBefore: .distantFuture,
        limit: 100
    )
    let row = try #require(pending.first { $0.moment.id == page.id })
    #expect(try database.embeddings.save([marker], for: row, model: "test-model"))
}

private func expectNothingLeft(in database: RecallDatabase, at file: URL, _ old: OldMac) throws {
    for index in Schema.searchIndexes {
        try database.database.execute(
            "CREATE VIRTUAL TABLE temp.\(index)_seen USING fts5vocab(main, \(index), row)"
        )
        for word in words {
            let count = try number(
                "SELECT count(*) FROM temp.\(index)_seen WHERE term LIKE '\(word)%'",
                in: database
            )
            #expect(count == 0, "\(word) in \(index)")
        }
        try database.database.execute("DROP TABLE temp.\(index)_seen")
        try database.database.execute(
            "INSERT INTO \(index)(\(index), rank) VALUES ('integrity-check', 1)"
        )
    }
    #expect(try number("SELECT count(*) FROM moment_embeddings", in: database) == 0)
    #expect(try number("SELECT count(*) FROM embedding_vectors", in: database) == 0)
    let scanner = PageScanner(key: try #require(try old.keys.readKey(named: .database)))
    for word in words {
        let found = try scanner.pagesContaining(word, databaseURL: file)
        #expect(found.database == 0 && found.wal == 0, "\(word)")
    }
    let vector = try scanner.pagesContaining(VectorBlob.encode(marker), databaseURL: file)
    #expect(vector.database == 0 && vector.wal == 0)
}

private func restored(_ old: OldMac) async throws -> (RecallDatabase, URL) {
    let new = old.newMac()
    _ = try await new.restore(from: old.store).run(code: old.code)
    return (try new.open(), new.folder.appendingPathComponent(RecallDatabase.fileName))
}

@Suite struct BackupEmptiedPageTests {
    @Test(arguments: ["changed", "open"])
    func aPageEmptiedForItsOlderPicturesStaysEmptyAfterARestore(how: String) async throws {
        let old = try OldMac(moments: 0)
        let page = longPage()
        try old.database.moments.insert(page)
        try film("page", [1_010, 1_050], in: old.database)
        try saveVector(for: page, in: old.database)
        _ = try await old.backup().run(now: day)
        let scanner = PageScanner(key: try #require(try old.keys.readKey(named: .database)))
        let before = old.folder.appendingPathComponent(RecallDatabase.fileName)
        for bytes in words.map({ Data($0.utf8) }) + [VectorBlob.encode(marker)] {
            let found = try scanner.pagesContaining(bytes, databaseURL: before)
            #expect(found.database + found.wal > 0)
        }
        if how == "changed" {
            var longer = page
            longer.text += "\nharbor later"
            longer.updatedAt = at(2_000)
            try old.database.moments.update(longer)
        } else {
            for second in stride(from: 1_000.0, through: 2_000, by: 10) {
                old.database.moments.frontPages.saw(page.id, at: at(second))
            }
        }

        _ = try old.database.deleteRecords(from: at(1_900), to: at(2_100))
        try await old.backup().sendDeletions()
        let (new, file) = try await restored(old)

        let left = try #require(
            try new.moments.moments(from: .distantPast, to: .distantFuture).first
        )
        #expect(left.id == page.id && left.isEmptied)
        #expect(left.appName == "Notes")
        #expect(
            try number("SELECT count(*) FROM frames WHERE moment_rowid IS NOT NULL", in: new) == 2
        )
        try expectNothingLeft(in: new, at: file, old)
        try expectSame(new, as: old.database)
    }

    @Test(arguments: [999.5, 1_000])
    func anEmptiedPageThatALaterDeletionKeepsIsKept(from start: Double) async throws {
        let old = try OldMac(moments: 0)
        let page = longPage()
        try old.database.moments.insert(page)
        try film("before", [995], in: old.database)
        try film("page", [1_010, 1_050], in: old.database)
        _ = try await old.backup().run(now: day)
        var longer = page
        longer.updatedAt = at(2_000)
        try old.database.moments.update(longer)
        _ = try old.database.deleteRecords(from: at(1_900), to: at(2_100))

        _ = try old.database.deleteRecords(from: at(start), to: at(1_060))
        try await old.backup().sendDeletions()
        let (new, file) = try await restored(old)

        #expect(try new.moments.count() == 1)
        #expect(try number("SELECT count(*) FROM frames", in: new) == 1)
        try expectNothingLeft(in: new, at: file, old)
        try expectSame(new, as: old.database)
    }

    @Test func anEmptiedPageThatIsDeletedLaterGoes() async throws {
        let old = try OldMac(moments: 0)
        let page = longPage()
        try old.database.moments.insert(page)
        try film("page", [1_010, 1_050], in: old.database)
        _ = try await old.backup().run(now: day)
        var longer = page
        longer.updatedAt = at(2_000)
        try old.database.moments.update(longer)
        _ = try old.database.deleteRecords(from: at(1_900), to: at(2_100))

        _ = try old.database.deleteRecords(from: at(900), to: at(2_100))
        try await old.backup().sendDeletions()
        let (new, file) = try await restored(old)

        #expect(try new.moments.count() == 0)
        try expectNothingLeft(in: new, at: file, old)
        try expectSame(new, as: old.database)
    }

    @Test func aRecallWindowShowingAnEmptiedPageGoes() async throws {
        let old = try OldMac(moments: 0)
        let page = longPage()
        try old.database.moments.insert(page)
        try film("page", [1_010, 1_050], in: old.database)
        let copy = Moment(
            timestamp: at(1_500),
            appName: "Recall",
            bundleID: OwnApp.bundleID,
            windowTitle: "Recall",
            text: "harbor \(words[0])",
            source: .accessibility
        )
        try old.database.moments.insert(copy)
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteCopies(from: at(1_400), to: .distantFuture)
        var longer = page
        longer.updatedAt = at(2_000)
        try old.database.moments.update(longer)

        _ = try old.database.deleteRecords(from: at(1_900), to: at(2_100))
        try await old.backup().sendDeletions()
        let (new, file) = try await restored(old)

        #expect(try new.moments.count() == 1)
        try expectNothingLeft(in: new, at: file, old)
        try expectSame(new, as: old.database)
    }

    @Test(arguments: [false, true])
    func onlyThePageThatStartedThenIsEmptied(isSame: Bool) throws {
        let old = try OldMac(moments: 0)
        let page = longPage()
        try old.database.moments.insert(page)
        try film("page", [1_010, 1_050], in: old.database)
        let line = try old.database.backupLine()
        var rows = DeletedRows()
        rows.emptied = [
            .init(
                id: page.id.uuidString,
                time: at(isSame ? 1_000 : 999).timeIntervalSince1970,
                end: at(1_050).timeIntervalSince1970
            )
        ]
        try old.database.replay(
            BackupDeletion(
                line: line.id,
                number: 1,
                start: at(5_000).timeIntervalSince1970,
                end: at(5_010).timeIntervalSince1970,
                rows: rows
            )
        )
        let left = try #require(
            try old.database.moments.moments(from: .distantPast, to: .distantFuture).first
        )
        #expect(left.isEmptied == isSame)
        #expect(left.text == (isSame ? "" : page.text))
        #expect(left.updatedAt == at(isSame ? 1_050 : 1_100))
    }

    @Test func aRecordThatDoesNotKnowEmptiedPagesStopsTheRestore() async throws {
        let old = try OldMac(moments: 0)
        let page = longPage()
        try old.database.moments.insert(page)
        try film("page", [1_010, 1_050], in: old.database)
        _ = try await old.backup().run(now: day)
        var longer = page
        longer.updatedAt = at(2_000)
        try old.database.moments.update(longer)
        _ = try old.database.deleteRecords(from: at(1_900), to: at(2_100))
        try await old.backup().sendDeletions()
        let name = try #require(try await old.files().first { $0.contains("/deletions/") })
        let keys = try RecoveryKeys(from: old.keys)
        let header = Data("RCLD".utf8) + Data([1])
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: keys.database),
            info: Data("recall backup deletion 1".utf8),
            outputByteCount: 32
        )

        for leavesOut in [false, true] {
            try old.damage(name) { data in
                let box = try? AES.GCM.SealedBox(combined: Data(data.dropFirst(header.count)))
                guard let box,
                    let plain = try? AES.GCM.open(box, using: key, authenticating: header),
                    var record = try? JSONSerialization.jsonObject(with: plain) as? [String: Any],
                    var rows = record["rows"] as? [String: Any]
                else {
                    Issue.record("The record could not be opened")
                    return
                }
                #expect((rows["emptied"] as? [Any])?.count == 1)
                if leavesOut { rows["emptied"] = nil }
                record["rows"] = rows
                guard let changed = try? JSONSerialization.data(withJSONObject: record),
                    let sealed = try? AES.GCM.seal(changed, using: key, authenticating: header)
                        .combined
                else {
                    Issue.record("The record could not be sealed")
                    return
                }
                data = header + sealed
            }
            let new = old.newMac(leavesOut ? "without" : "with")
            if leavesOut {
                await #expect(throws: HistoryBackupError.deletionsUnreadable) {
                    _ = try await new.restore(from: old.store).run(code: old.code)
                }
                #expect(new.isUntouched)
            } else {
                _ = try await new.restore(from: old.store).run(code: old.code)
                try expectSame(try new.open(), as: old.database)
            }
        }
    }

    @Test func aRolledBackDeletionLeavesTheOpenPageAndNoWatch() throws {
        let old = try OldMac(moments: 0)
        let page = longPage(to: 2_000)
        try old.database.moments.insert(page)
        _ = try old.database.backupLine()
        #expect(throws: BackupStop.self) {
            _ = try old.database.inTransaction {
                try old.database.recordingForBackup(
                    from: at(1_900),
                    to: at(2_100),
                    unless: false
                ) {
                    try old.database.moments.empty(page.id, endingAt: nil)
                    throw BackupStop.now
                }
            }
        }
        #expect(
            try old.database.moments.moments(from: .distantPast, to: .distantFuture).map(\.text)
                == [page.text]
        )
        #expect(try number("SELECT count(*) FROM sqlite_temp_master", in: old.database) == 0)
        #expect(try !old.database.hasDeletionsWaitingForBackup())
    }
}
