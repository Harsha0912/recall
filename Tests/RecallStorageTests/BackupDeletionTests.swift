import CryptoKit
import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let day = backupDay
private let forever = Date.distantFuture

private func at(_ seconds: Double) -> Date { day.addingTimeInterval(seconds) }

private func titles(in database: RecallDatabase) throws -> Set<String> {
    Set(try database.moments.search("harbor", limit: 1_000).map(\.moment.windowTitle))
}

private func restored(_ old: OldMac, _ name: String = "new") async throws
    -> (result: RestoredHistory, database: RecallDatabase)
{
    let new = old.newMac(name)
    let result = try await new.restore(from: old.store).run(code: old.code)
    return (result, try new.open())
}

@Suite struct BackupDeletionTests {
    @Test func nothingIsRecordedUntilBackupIsUsed() throws {
        let old = try OldMac()
        let deleted = try old.database.deleteRecords(from: at(0), to: at(5))
        #expect(!deleted.backupRemovalPending)
        #expect(!old.database.hasPendingPurge)
        #expect(try old.database.recordedLine() == nil)
        #expect(try !Schema.hasTable("backup_deletions", in: old.database.database))
        #expect(try !old.database.hasDeletionsWaitingForBackup())
        #expect(try old.database.schemaVersion() == Schema.latestVersion)
    }

    @Test func historyDeletedAfterTheBackupStaysGoneOnTheNewMac() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        #expect(try old.database.deleteRecords(from: at(30), to: forever).backupRemovalPending)
        #expect(try old.database.deleteRecords(from: at(3), to: at(6)).backupRemovalPending)
        try await old.backup().sendDeletions()

        let (result, new) = try await restored(old)

        #expect(result.deletionsReplayed == 2)
        try expectSame(new, as: old.database)
        #expect(try titles(in: new) == titles(in: old.database))
        #expect(try !titles(in: new).contains("Window 4"))
        #expect(try !titles(in: new).contains("Window 35"))
        #expect(try new.transcripts.search("lighthouse").count == 0)
        let folder = old.root.appendingPathComponent("new")
        let scan = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!scan.contains { $0.contains("-backup-") || $0 == "backup-staging" })
    }

    @Test func aDeletedWordIsGoneFromTheRestoredFileItself() async throws {
        let old = try OldMac()
        try old.database.moments.insert(
            Moment(
                timestamp: at(500),
                appName: "Notes",
                bundleID: "com.example.notes",
                windowTitle: "Secret",
                text: "zanzibarquokka appears once",
                source: .accessibility
            )
        )
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(499), to: at(501))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)
        #expect(try new.moments.search("zanzibarquokka").isEmpty)
        let key = try #require(try old.keys.readKey(named: .database))
        let file = old.root.appendingPathComponent("new/recall.db")
        let scanner = PageScanner(key: key)
        #expect(try scanner.pagesContaining("Harbor note", databaseURL: file).database > 0)
        let secret = try scanner.pagesContaining("zanzibarquokka", databaseURL: file)
        #expect(secret.database == 0 && secret.wal == 0)
    }

    @Test func aDeletedWordIsGoneFromTheRestoredSearchIndexes() async throws {
        let word = "zqvorbexlumnatic"
        let old = try OldMac()
        func save(_ text: String, at second: Double) throws {
            try old.database.moments.insert(
                Moment(
                    timestamp: at(second),
                    appName: "Notes",
                    bundleID: "com.example.notes",
                    windowTitle: "Index",
                    text: text,
                    source: .accessibility
                )
            )
            try old.database.transcripts.insert(
                TranscriptRecord(
                    stream: .mic,
                    startedAt: at(second),
                    endedAt: at(second + 2),
                    text: "spoken \(text)"
                )
            )
        }
        for index in 0..<30 { try save("before \(index) zqvorbit", at: 1_000 + Double(index) * 10) }
        try save("\(word) appears once", at: 2_000)
        for index in 0..<30 { try save("after \(index) zqvorbit", at: 3_000 + Double(index) * 10) }
        _ = try await old.backup().run(now: day)
        #expect(try indexedWords(like: "\(word)%", in: old.database) == [1, 1])

        _ = try old.database.deleteRecords(from: at(1_999), to: at(2_005))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        #expect(try indexedWords(like: "\(word)%", in: new) == [0, 0])
        #expect(try indexedWords(like: "zqvorbit%", in: new) == [1, 1])
        for index in Schema.searchIndexes {
            try new.database.execute(
                "INSERT INTO \(index)(\(index), rank) VALUES ('integrity-check', 1)"
            )
        }
        #expect(!new.hasPendingPurge)
        let key = try #require(try old.keys.readKey(named: .database))
        let file = old.root.appendingPathComponent("new/recall.db")
        let found = try PageScanner(key: key).pagesContaining(word, databaseURL: file)
        #expect(found.database == 0 && found.wal == 0)
        try expectSame(new, as: old.database)
    }

    private func indexedWords(like pattern: String, in database: RecallDatabase) throws -> [Int] {
        try Schema.searchIndexes.map { index in
            try database.database.execute(
                "CREATE VIRTUAL TABLE temp.\(index)_words USING fts5vocab(main, \(index), row)"
            )
            var count = 0
            do {
                let words = try database.database.prepare(
                    "SELECT count(*) FROM temp.\(index)_words WHERE term LIKE ?"
                )
                try words.bind(pattern, at: 1)
                if try words.step() { count = words.int(at: 0) }
            }
            try database.database.execute("DROP TABLE temp.\(index)_words")
            return count
        }
    }

    @Test func theNextBackupDropsTheDeletedHistoryAndItsRecords() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(30), to: forever)
        try await old.backup().sendDeletions()
        #expect(try await old.files().contains { $0.contains("/deletions/") })
        #expect(try old.database.hasDeletionsWaitingForBackup())

        _ = try await old.backup().run(now: at(60))

        #expect(try await !old.files().contains { $0.contains("/deletions/") })
        #expect(try !old.database.hasDeletionsWaitingForBackup())
        let (result, new) = try await restored(old)
        #expect(result.deletionsReplayed == 0)
        try expectSame(new, as: old.database)

        _ = try old.database.deleteRecords(from: at(0), to: at(2))
        try await old.backup().sendDeletions()
        let (second, newer) = try await restored(old, "second")
        #expect(second.deletionsReplayed == 1)
        try expectSame(newer, as: old.database)
    }

    @Test func aDeletionDuringABackupStopsItBeforeItCounts() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let deleting = DeletingStore(
            inner: old.store,
            database: old.database,
            when: "part-"
        )
        await #expect(throws: HistoryBackupError.deletedMeanwhile) {
            _ = try await old.backup(to: deleting).run(now: at(60))
        }
        #expect(try old.database.hasDeletionsWaitingForBackup())
        let (result, new) = try await restored(old)
        #expect(result.madeAt == day)
        #expect(result.deletionsReplayed == 1)
        try expectSame(new, as: old.database)

        _ = try await old.backup().run(now: at(120))
        #expect(try await old.files().count { $0.hasSuffix("/manifest") } == 1)
        let (after, newer) = try await restored(old, "after")
        #expect(after.deletionsReplayed == 0)
        try expectSame(newer, as: old.database)
    }

    @Test func deletedHistoryStaysGoneWhereverTheConnectionDrops() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        try await old.backup().sendDeletions()
        _ = try old.database.deleteRecords(from: at(30), to: forever)
        try await old.backup().sendDeletions()
        var stops = 0
        while true {
            var finished = false
            let failing = FailingStore(inner: old.store, calls: Calls(stops))
            do {
                finished = try await old.backup(to: failing).run(now: at(60)).leftovers.isEmpty
            } catch BackupStop.now {}
            let (_, new) = try await restored(old, "after-\(stops)")
            try expectSame(new, as: old.database)
            #expect(try titles(in: new) == titles(in: old.database))
            stops += 1
            try #require(stops < 200)
            if finished { break }
        }
        #expect(stops > 6)
        #expect(try !old.database.hasDeletionsWaitingForBackup())
    }

    @Test func aMissingOrDamagedDeletionRecordStopsTheRestore() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        for second in [2.0, 8, 14] {
            _ = try old.database.deleteRecords(from: at(second), to: at(second + 1))
        }
        try await old.backup().sendDeletions()
        let records = try await old.files().filter { $0.contains("/deletions/") }
        #expect(records.count == 3)
        for name in records {
            let url = old.store.folder.appendingPathComponent(name)
            let good = try Data(contentsOf: url)
            let keys = try RecoveryKeys(from: old.keys)
            for index in good.indices {
                try old.damage(name) { $0[index] ^= 1 }
                #expect(throws: HistoryBackupError.deletionsUnreadable) {
                    _ = try BackupDeletion.open(Data(contentsOf: url), with: keys)
                }
                if index % 16 == 0 {
                    let new = old.newMac()
                    await #expect(throws: HistoryBackupError.deletionsUnreadable) {
                        _ = try await new.restore(from: old.store).run(code: old.code)
                    }
                    #expect(new.isUntouched)
                }
                try good.write(to: url)
            }
        }
        for name in records.dropLast() {
            let url = old.store.folder.appendingPathComponent(name)
            let good = try Data(contentsOf: url)
            try FileManager.default.removeItem(at: url)
            await #expect(throws: HistoryBackupError.deletionsUnreadable) {
                _ = try await old.newMac().restore(from: old.store).run(code: old.code)
            }
            try good.write(to: url)
        }
        let first = old.store.folder.appendingPathComponent(records[0])
        let second = old.store.folder.appendingPathComponent(records[1])
        let good = try Data(contentsOf: first)
        try Data(contentsOf: second).write(to: first)
        await #expect(throws: HistoryBackupError.deletionsUnreadable) {
            _ = try await old.newMac().restore(from: old.store).run(code: old.code)
        }
        try good.write(to: first)
        let (result, new) = try await restored(old)
        #expect(result.deletionsReplayed == 3)
        try expectSame(new, as: old.database)
    }

    @Test func aDeletedRangeSurvivesTheTripExactly() throws {
        let keys = try RecoveryKeys(database: DatabaseKey.random(), media: DatabaseKey.random())
        var ends: [Date] = [.distantPast, .distantFuture, Date(timeIntervalSince1970: 0)]
        for _ in 0..<5_000 {
            ends.append(Date(timeIntervalSinceReferenceDate: .random(in: 0..<2_000_000_000)))
        }
        for date in ends {
            let bound = date.timeIntervalSince1970
            let sent = BackupDeletion(
                line: UUID(),
                number: 1,
                start: bound,
                end: bound
            )
            let back = try BackupDeletion.open(sent.sealed(with: keys), with: keys)
            #expect(back == sent)
            #expect(back.range.from.timeIntervalSince1970 == bound)
        }
    }

    @Test func aRecordedRecallWindowDoesNotOutliveWhatItShowed() async throws {
        let old = try OldMac(moments: 0)
        let hour: Double = 3_600
        let kept = page("kept", from: 0.5 * hour, to: 0.6 * hour)
        let page = page("page", from: hour, to: 1.6 * hour)
        try old.database.moments.insert(kept)
        try old.database.moments.insert(page)
        let early = try recordWindow("early", from: 0.7 * hour, in: old.database)
        let shown = try recordWindow("shown", from: 1.5 * hour, in: old.database)
        _ = try await old.backup().run(now: day)
        var longer = page
        longer.updatedAt = at(2.5 * hour)
        #expect(try old.database.moments.update(longer, replacing: page))

        _ = try old.database.deleteRecords(from: at(2 * hour), to: at(3 * hour))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        for database in [old.database, new] {
            let left = try database.moments.moments(from: .distantPast, to: .distantFuture)
            #expect(Set(left.map(\.id)) == [kept.id, early])
            #expect(!left.map(\.id).contains(shown))
            #expect(try windowVideos(in: database) == ["media/video/day/early.mp4.enc"])
        }
    }

    @Test func aRecordedRecallWindowThatGrewAfterTheBackupGoesToo() async throws {
        let old = try OldMac(moments: 0)
        let copy = try recordWindow("grew", from: 100, in: old.database)
        _ = try await old.backup().run(now: day)
        let saved = try #require(
            try old.database.moments.moments(from: .distantPast, to: .distantFuture).first
        )
        var longer = saved
        longer.updatedAt = at(140)
        #expect(try old.database.moments.update(longer, replacing: saved))
        try old.database.moments.insert(page("deleted", from: 130, to: 135))

        _ = try old.database.deleteRecords(from: at(129), to: at(136))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        for database in [old.database, new] {
            let left = try database.moments.moments(from: .distantPast, to: .distantFuture)
            #expect(!left.map(\.id).contains(copy))
            #expect(try windowVideos(in: database).isEmpty)
        }
    }

    @Test func aRecordedRecallWindowGoesWithVideoTheBackupNeverHeld() async throws {
        let old = try OldMac(moments: 0)
        let copy = try recordWindow("shown", from: 117, in: old.database)
        _ = try await old.backup().run(now: day)
        _ = try old.database.insertVideo(windowVideo("screen", from: 115, to: 125), frames: [])

        _ = try old.database.deleteRecords(from: at(122), to: at(180))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        for database in [old.database, new] {
            let left = try database.moments.moments(from: .distantPast, to: .distantFuture)
            #expect(!left.map(\.id).contains(copy))
            #expect(try windowVideos(in: database).isEmpty)
        }
    }

    @Test func aRecallWindowThatCleanupRemovedDoesNotBringADeletedPageBack() async throws {
        let old = try OldMac(moments: 0)
        let page = page("page", from: 1_000, to: 1_100)
        try old.database.moments.insert(page)
        try old.database.moments.insert(self.page("other", from: 5_000, to: 5_100))
        let early = try recordWindow("early", from: 300, in: old.database)
        try recordWindow("shown", from: 8_000, in: old.database)
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteCopies(from: at(7_000), to: forever)
        var longer = page
        longer.updatedAt = at(2_000)
        #expect(try old.database.moments.update(longer, replacing: page))

        _ = try old.database.deleteRecords(from: at(1_900), to: at(1_950))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        for database in [old.database, new] {
            let left = try database.moments.moments(from: .distantPast, to: .distantFuture)
            #expect(Set(left.map(\.windowTitle)) == ["early", "other"])
            #expect(left.contains { $0.id == early })
            #expect(try windowVideos(in: database) == ["media/video/day/early.mp4.enc"])
        }
    }

    @Test(arguments: ["page", "video", "audio", "speech", "pin"])
    func aRecallWindowCleanupRemovedGoesWithWhateverWasDeleted(_ kind: String) async throws {
        let old = try OldMac(moments: 0)
        try old.database.moments.insert(page("other", from: 5_000, to: 5_100))
        let (start, end) = (at(1_000), at(1_060))
        switch kind {
        case "page": try old.database.moments.insert(page("page", from: 1_000, to: 1_060))
        case "video":
            _ = try old.database.insertVideo(
                windowVideo("screen", from: 1_000, to: 1_060),
                frames: []
            )
        case "audio":
            _ = try old.database.audioSegments.insert(
                AudioSegment(
                    stream: .mic,
                    file: "media/audio/day/said.m4a.enc",
                    startedAt: start,
                    endedAt: end,
                    bytes: 10
                )
            )
        case "pin":
            try old.database.pins.insert(Pin(time: start, app: "Notes", title: "harbor"))
        default:
            try old.database.transcripts.insert(
                TranscriptRecord(stream: .mic, startedAt: start, endedAt: end, text: "harbor")
            )
        }
        try recordWindow("early", from: 500, in: old.database)
        try recordWindow("shown", from: 8_000, in: old.database)
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteCopies(from: at(7_000), to: forever)

        _ = try old.database.deleteRecords(from: at(900), to: at(1_100))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        try expectSame(new, as: old.database)
        #expect(try allTitles(in: new) == ["early", "other"])
        #expect(try windowVideos(in: new) == ["media/video/day/early.mp4.enc"])
    }

    @Test func aRecallWindowShowingAPageFromBeforeTheClockMovedStaysGone() async throws {
        let old = try OldMac(moments: 0)
        let page = page("page", from: 1_500, to: 500)
        try old.database.moments.insert(page)
        try recordWindow("shown", from: 3_000, in: old.database)
        _ = try await old.backup().run(now: day)
        var longer = page
        longer.updatedAt = at(4_000)
        #expect(try old.database.moments.update(longer, replacing: page))
        _ = try old.database.deleteCopies(from: at(2_900), to: forever)

        _ = try old.database.deleteRecords(from: at(1_000), to: at(2_000))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        try expectSame(new, as: old.database)
        #expect(try allTitles(in: new).isEmpty)
        #expect(try windowVideos(in: new).isEmpty)
    }

    @Test func aKeptPageThatLooksLongerInTheBackupKeepsItsRecallWindow() async throws {
        let old = try OldMac(moments: 0)
        let page = page("kept", from: 1_500, to: 4_000)
        try old.database.moments.insert(page)
        try recordWindow("shown", from: 3_000, in: old.database)
        _ = try await old.backup().run(now: day)
        var shorter = page
        shorter.updatedAt = at(500)
        #expect(try old.database.moments.update(shorter, replacing: page))

        _ = try old.database.deleteRecords(from: at(1_000), to: at(2_000))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        #expect(try allTitles(in: old.database) == ["kept", "shown"])
        #expect(try allTitles(in: new) == ["kept", "shown"])
        #expect(try windowVideos(in: new) == ["media/video/day/shown.mp4.enc"])
    }

    @Test func aRecordedRecallWindowTakesThePictureThatCleanupRemovedFirst() async throws {
        let old = try OldMac(moments: 0)
        try recordWindow("shown", from: 100, in: old.database)
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteCopyVideo(endedBefore: at(150))
        _ = try old.database.insertVideo(windowVideo("screen", from: 0, to: 300), frames: [])

        _ = try old.database.deleteRecords(from: at(250), to: at(400))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        for database in [old.database, new] {
            #expect(try allTitles(in: database).isEmpty)
            #expect(try windowVideos(in: database).isEmpty)
        }
    }

    @Test func aRecallWindowDeletedAtItsFirstSecondTakesItsLaterPicture() async throws {
        let old = try OldMac(moments: 0)
        try recordWindow("shown", from: 1_000, pictureAfter: 1, in: old.database)
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteCopyVideo(endedBefore: at(1_100))

        _ = try old.database.deleteRecords(from: at(995), to: at(1_000.5))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        try expectSame(new, as: old.database)
        #expect(try allTitles(in: new).isEmpty)
        #expect(try windowVideos(in: new).isEmpty)
    }

    @Test func aDeletionThatTouchesNothingInTheBackupLeavesItsRecallWindows() async throws {
        let old = try OldMac(moments: 0)
        try old.database.moments.insert(page("page", from: 1_000, to: 1_100))
        try recordWindow("shown", from: 1_500, in: old.database)
        _ = try await old.backup().run(now: day)

        _ = try old.database.deleteRecords(from: at(1_200), to: at(1_300))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)

        try expectSame(new, as: old.database)
        #expect(try windowVideos(in: new) == ["media/video/day/shown.mp4.enc"])
    }

    private func page(_ title: String, from start: Double, to end: Double) -> Moment {
        Moment(
            timestamp: at(start),
            appName: "Notes",
            bundleID: "com.example.notes",
            windowTitle: title,
            text: "harbor \(title)",
            source: .accessibility,
            updatedAt: at(end)
        )
    }

    private func windowVideo(_ name: String, from start: Double, to end: Double) -> VideoSegment {
        VideoSegment(
            displayID: 1,
            file: "media/video/day/\(name).mp4.enc",
            startedAt: at(start),
            endedAt: at(end),
            bytes: 10,
            width: 64,
            height: 36
        )
    }

    private func allTitles(in database: RecallDatabase) throws -> Set<String> {
        Set(
            try database.moments.moments(from: .distantPast, to: .distantFuture)
                .map(\.windowTitle)
        )
    }

    private func windowVideos(in database: RecallDatabase) throws -> [String] {
        try database.video.segments(from: .distantPast, to: .distantFuture).map(\.file)
            .filter { $0.hasPrefix("media/video/day/") }
    }

    @discardableResult
    private func recordWindow(
        _ name: String,
        from start: Double,
        pictureAfter wait: Double = 0,
        in database: RecallDatabase
    ) throws -> UUID {
        let copy = Moment(
            timestamp: at(start),
            appName: "Recall",
            bundleID: OwnApp.bundleID,
            windowTitle: name,
            text: "harbor \(name)",
            source: .accessibility,
            updatedAt: at(start + 2)
        )
        try database.moments.insert(copy)
        _ = try database.insertVideo(
            windowVideo(name, from: start + wait, to: start + 2),
            frames: [
                PendingFrame(
                    capturedAt: at(start + 1),
                    offsetMilliseconds: Int((1 - wait) * 1_000)
                )
            ],
            showing: [copy.id]
        )
        return copy.id
    }

    @Test func whateverADeletionTakesAlongIsGoneFromTheBackupToo() async throws {
        let old = try OldMac()
        try old.database.pins.insert(Pin(time: at(9_000), app: "Notes", title: "Far"))
        try old.database.pins.insert(Pin(time: at(5_000), app: "Notes", title: "Signal"))
        _ = try old.database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: "media/video/day/linked.mp4.enc",
                startedAt: at(20),
                endedAt: at(25),
                bytes: 10,
                width: 64,
                height: 36
            ),
            frames: [PendingFrame(capturedAt: at(21), offsetMilliseconds: 1_000)]
        )
        _ = try await old.backup().run(now: day)
        let all = (Date.distantPast, forever)
        #expect(try old.database.video.frames(from: all.0, to: all.1).first?.momentRowID != nil)
        let start = day.timeIntervalSince1970
        try old.database.database.execute(
            """
            CREATE TEMP TRIGGER rule AFTER DELETE ON main.pins WHEN OLD.title = 'Signal' BEGIN
                DELETE FROM moments WHERE window_title = 'Window 7';
                DELETE FROM pins WHERE title = 'Far';
                DELETE FROM video_segments WHERE started_at = \(start + 60);
                DELETE FROM audio_segments WHERE started_at = \(start + 120);
                DELETE FROM transcript_segments WHERE started_at = \(start + 180);
                UPDATE frames SET moment_rowid = NULL;
            END;
            """
        )

        let deleted = try old.database.deleteRecords(from: at(4_990), to: at(5_010))

        #expect(deleted.backupRemovalPending)
        let rows = try #require(try old.database.deletionsWaitingForBackup().first?.rows)
        #expect(rows.moments.count == 1 && rows.video.count == 1 && rows.audio.count == 1)
        #expect(rows.pins.count == 1 && rows.transcripts.count == 1)
        #expect(rows.unlinkedFrames.count == 1)
        #expect(try old.database.moments.count() == 39)
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)
        #expect(try old.database.transcripts.pendingAudioSegments().count == 1)
        try old.database.database.execute(
            """
            INSERT INTO transcript_segments (audio_segment_id, stream, started_at, ended_at, text)
            SELECT id, stream, started_at, ended_at, '' FROM audio_segments
            WHERE started_at = \(start + 180);
            """
        )
        try expectSame(new, as: old.database)
        #expect(try !titles(in: new).contains("Window 7"))
        #expect(
            try new.video.frames(from: all.0, to: all.1)
                == old.database.video.frames(from: all.0, to: all.1)
        )
    }

    @Test func timeAwayInADeletedRangeStaysDeleted() async throws {
        let old = try OldMac()
        for (start, end) in [(2_000.0, 2_600.0), (2_900, 3_500), (4_500, 5_500), (6_000, 6_600)] {
            try old.database.moments.recordAway(from: at(start), to: at(end))
        }
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(1_900), to: at(3_000))
        _ = try old.database.deleteRecords(from: at(4_800), to: at(5_000))
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)
        try expectSame(new, as: old.database)
        #expect(
            try new.moments.awayStretches(from: .distantPast, to: forever).map(\.start)
                == [3_000, 4_500, 5_000, 6_000].map(at)
        )
    }

    private func pageOpenWhileTheClockMovedBack(_ title: String, from start: Double, to end: Double)
        -> Moment
    {
        Moment(
            timestamp: at(start),
            appName: "Notes",
            bundleID: "com.example.notes",
            windowTitle: title,
            text: "harbor \(title)",
            source: .accessibility,
            updatedAt: at(end)
        )
    }

    @Test func aPageOpenWhileTheClockMovedBackStaysDeleted() async throws {
        let old = try OldMac(moments: 0)
        var gone = pageOpenWhileTheClockMovedBack("gone", from: 1_500, to: -300)
        let kept = pageOpenWhileTheClockMovedBack("kept", from: 1_600, to: -200)
        try old.database.moments.insert(gone)
        try old.database.moments.insert(kept)
        _ = try await old.backup().run(now: day)
        gone.updatedAt = at(300)
        try old.database.moments.update(gone)

        _ = try old.database.deleteRecords(from: at(0), to: forever)
        #expect(try titles(in: old.database) == ["kept"])
        let rows = try #require(try old.database.deletionsWaitingForBackup().first?.rows)
        #expect(rows.keptMoments == [kept.id.uuidString])
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)
        #expect(try titles(in: new) == ["kept"])
    }

    @Test func rowsThatEndBeforeTheyStartAreRecordedWhenARuleTakesThem() async throws {
        let old = try OldMac(moments: 0)
        let page = pageOpenWhileTheClockMovedBack("clock", from: 1_500, to: -300)
        try old.database.moments.insert(page)
        try old.database.pins.insert(Pin(time: at(1_600), app: "Notes", title: "Signal"))
        let file = "media/video/day/clock.mp4.enc"
        try old.database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: "media/audio/day/clock.m4a.enc",
                startedAt: at(1_500),
                endedAt: at(500),
                bytes: 10
            )
        )
        try old.database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: at(1_500),
                endedAt: at(500),
                text: "clock words"
            )
        )
        _ = try old.database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: file,
                startedAt: at(1_500),
                endedAt: at(500),
                bytes: 10,
                width: 64,
                height: 36
            )
        )
        _ = try await old.backup().run(now: day)
        try old.database.database.execute(
            """
            CREATE TEMP TRIGGER rule AFTER DELETE ON main.pins WHEN OLD.title = 'Signal' BEGIN
                DELETE FROM moments WHERE window_title = 'clock';
                DELETE FROM video_segments WHERE file = '\(file)';
                DELETE FROM audio_segments WHERE file LIKE '%clock%';
                DELETE FROM transcript_segments WHERE text = 'clock words';
            END;
            """
        )
        _ = try old.database.deleteRecords(from: at(1_000), to: at(2_000))
        #expect(try titles(in: old.database).isEmpty)
        let rows = try #require(try old.database.deletionsWaitingForBackup().first?.rows)
        #expect(rows.video.count == 1 && rows.audio.count == 1 && rows.transcripts.count == 1)
        try await old.backup().sendDeletions()
        let (_, new) = try await restored(old)
        #expect(try titles(in: new).isEmpty)
        try expectSame(new, as: old.database)
    }

    @Test func aReplayTakesNothingThatWasNotRecorded() throws {
        let old = try OldMac()
        let line = try old.database.backupLine()
        let all = (Date.distantPast, forever)
        let pin = try #require(try old.database.pins.newest().first)
        let record = try #require(try old.database.transcripts.search("lighthouse").first?.record)
        let video = try old.database.video.segments(from: all.0, to: all.1).count
        var rows = DeletedRows(moments: [UUID().uuidString], video: ["media/video/none"])
        rows.pins = [.init(id: try #require(pin.id), time: 1)]
        rows.transcripts = [.init(id: try #require(record.id), time: 1)]
        try old.database.replay(
            BackupDeletion(
                line: line.id,
                number: 1,
                start: at(5_000).timeIntervalSince1970,
                end: at(5_010).timeIntervalSince1970,
                rows: rows
            )
        )
        #expect(try old.database.moments.count() == 40)
        #expect(try old.database.pins.newest().count == 1)
        #expect(try old.database.transcripts.search("lighthouse").count == 4)
        #expect(try old.database.video.segments(from: all.0, to: all.1).count == video)
        #expect(try !old.database.hasDeletionsWaitingForBackup())
    }

    private func leftoverWatches(in database: RecallDatabase) throws -> Int {
        let count = try database.database.prepare("SELECT count(*) FROM sqlite_temp_master")
        return try count.step() ? count.int(at: 0) : 0
    }

    @Test func aRolledBackDeletionLeavesNoRecord() throws {
        let old = try OldMac()
        let line = try old.database.backupLine()
        let file = try old.media.write(
            Data("unsaved".utf8),
            kind: .audio,
            startedAt: at(1),
            fileExtension: "m4a"
        )
        try PendingMediaRows.keep(
            .audio(
                AudioSegment(
                    stream: .mic,
                    file: file,
                    startedAt: at(1),
                    endedAt: at(2),
                    bytes: 7
                )
            ),
            in: old.media
        )
        let media = MediaFolder(dataDirectory: old.folder)
        #expect(throws: BackupStop.self) {
            _ = try old.database.deleteRecords(
                from: .distantPast,
                to: forever,
                discardPendingIn: media,
                removePending: { _ in throw BackupStop.now }
            )
        }
        #expect(FileManager.default.fileExists(atPath: try media.url(for: file).path))
        #expect(try old.database.moments.count() == 40)
        #expect(try old.database.recordedLine() == line)
        #expect(try !old.database.hasDeletionsWaitingForBackup())
        #expect(old.database.hasPendingPurge)
        #expect(try leftoverWatches(in: old.database) == 0)
        #expect(try old.database.deleteRecords(from: at(3), to: at(6)).backupRemovalPending)
        #expect(try old.database.deleteRecords(from: at(8), to: at(9)).backupRemovalPending)
        #expect(try leftoverWatches(in: old.database) == 0)
        #expect(try old.database.deletionsWaitingForBackup().map(\.number) == [1, 2])
    }

    @Test func aDeletionIsRecordedBeforeItsScrubAndNoCopyIsMadeBetweenTheSteps() throws {
        let old = try OldMac()
        _ = try old.database.backupLine()
        let key = try #require(try old.keys.readKey(named: .database))
        let copy = old.root.appendingPathComponent("copy.db")
        func isRefused() -> Bool {
            do {
                _ = try old.database.copyForBackup(to: copy, key: key)
                return false
            } catch {
                return error as? HistoryBackupError == .deletionUnfinished
            }
        }
        var recorded: [Int] = []
        var refused: [Bool] = []
        _ = try old.database.deleteRecords(
            from: at(3),
            to: at(6),
            beforeScrub: { _ in
                recorded = (try? old.database.deletionsWaitingForBackup().map(\.number)) ?? []
                refused.append(isRefused())
            }
        )
        #expect(recorded == [1])
        #expect(refused == [true])

        try old.database.markPurgePending()
        let finished = try old.database.purgeText(
            pages: 1,
            afterStep: { _ in refused.append(isRefused()) }
        )
        #expect(finished)
        #expect(refused.count > 2 && !refused.contains(false))
        let copied = try old.database.copyForBackup(to: copy, key: key)
        #expect(copied.line?.deletions == 1)
    }

    @Test func aDeletionWhileARecordIsSentIsSentBeforeTheLongUpload() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(30), to: at(33))
        let store = DeletingStore(
            inner: old.store,
            database: old.database,
            when: "/deletions/",
            refusing: "part-"
        )
        await #expect(throws: BackupStop.self) {
            _ = try await old.backup(to: store).run(now: at(60))
        }
        let (result, new) = try await restored(old)
        #expect(result.madeAt == day)
        #expect(result.deletionsReplayed == 2)
        try expectSame(new, as: old.database)
    }

    @Test func aDeletionAfterTheLastCheckIsSentBeforeTheBackupReturns() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let store = DeletingStore(
            inner: old.store,
            database: old.database,
            when: "/manifest"
        )
        _ = try await old.backup(to: store).run(now: at(60))
        #expect(try old.database.hasDeletionsWaitingForBackup())
        let (result, new) = try await restored(old)
        #expect(result.madeAt == at(60))
        #expect(result.deletionsReplayed == 1)
        try expectSame(new, as: old.database)
    }

    @Test func aBackupReplacedDuringARestoreIsNotRestoredWithoutItsDeletions() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let seen = old.root.appendingPathComponent("seen", isDirectory: true)
        try FileManager.default.copyItem(at: old.store.folder, to: seen)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        _ = try await old.backup().run(now: at(60))
        let later = old.store.folder
        let new = old.newMac()
        let store = FolderBackupStore(folder: seen)
        var restore = new.restore(from: store)
        restore.reached = { step in
            guard step == .checked else { return }
            try FileManager.default.removeItem(at: seen)
            try FileManager.default.copyItem(at: later, to: seen)
        }
        await #expect(throws: HistoryBackupError.backupReplaced) {
            _ = try await restore.run(code: old.code)
        }
        #expect(new.isUntouched)
        _ = try await new.restore(from: store).run(code: old.code)
        try expectSame(try new.open(), as: old.database)
    }

    @Test func aCopiedFolderNeverReplaysWhatTheBackupAlreadyCovers() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(30), to: forever)
        for index in 50..<60 { try old.addMoment(index) }
        let keeping = KeepsHistoryStore(inner: old.store)
        #expect(try await !old.backup(to: keeping).run(now: at(60)).leftovers.isEmpty)
        #expect(try old.database.hasDeletionsWaitingForBackup())
        let source = try old.database.backupLine().id

        let folder = old.root.appendingPathComponent("copied", isDirectory: true)
        try FileManager.default.copyItem(at: old.folder, to: folder)
        let copied = try RecallDatabase.open(in: folder, keyStore: old.keys)
        try await old.backup(from: copied, in: folder).sendDeletions()
        #expect(try copied.backupLine().id != source)

        let new = old.newMac()
        let result = try await new.restore(from: old.store)
            .run(code: old.code, choosing: source)
        #expect(result.madeAt == at(60))
        #expect(result.deletionsReplayed == 0)
        try expectSame(try new.open(), as: old.database)
        #expect(try titles(in: new.open()).contains("Window 55"))
    }

    @Test(arguments: [false, true])
    func aBackupThatFinishedUnnoticedStillGetsLaterDeletions(hasEarlier: Bool) async throws {
        let old = try OldMac()
        if hasEarlier { _ = try await old.backup().run(now: day) }
        for index in 50..<60 { try old.addMoment(index) }
        let dropping = DropsAfterManifestStore(inner: old.store)
        await #expect(throws: BackupStop.self) {
            _ = try await old.backup(to: dropping).run(now: at(60))
        }
        let source = try old.database.backupLine().id
        let folder = old.root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.copyItem(at: old.folder, to: folder)
        let moved = try RecallDatabase.open(in: folder, keyStore: old.keys)
        _ = try moved.deleteRecords(from: at(50), to: at(55))
        try await old.backup(from: moved, in: folder).sendDeletions()
        #expect(try moved.backupLine().id != source)

        let (result, new) = try await restored(old)

        #expect(result.madeAt == at(60))
        #expect(result.deletionsReplayed == 1)
        try expectSame(new, as: moved)
        _ = try await old.backup(from: moved, in: folder).run(now: at(90))
        #expect(try await old.files().count { $0.hasSuffix("/manifest") } == (hasEarlier ? 3 : 2))
    }

    @Test func aMistakeInTheSettingsDoesNotHoldBackADeletion() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        try Data("{".utf8).write(to: old.folder.appendingPathComponent("config.json"))
        await #expect(throws: HistoryBackupError.settingsUnreadable) {
            _ = try await old.backup().run(now: at(60))
        }
        let (result, new) = try await restored(old)
        #expect(result.deletionsReplayed == 1)
        try expectSame(new, as: old.database)
    }

    @Test(arguments: [false, true])
    func aDeletionAlsoReachesABackupThatWasOutOfSight(bothAreThere: Bool) async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let away = old.root.appendingPathComponent("away", isDirectory: true)
        try FileManager.default.moveItem(at: old.store.folder, to: away)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        _ = try await old.backup().run(now: at(60))
        #expect(try old.database.hasDeletionsWaitingForBackup())
        #expect(try !old.database.hasDeletionsNewerThanLastBackup())

        if bothAreThere {
            for file in try await FolderBackupStore(folder: away).list()
            where file.name.contains("/history/") {
                try await old.store.put(away.appendingPathComponent(file.name), as: file.name)
            }
            let newest = try #require(
                try old.database.startedBackups().last.map { try old.names().manifest($0) }
            )
            try old.damage(newest) { $0[40] ^= 1 }
        } else {
            try FileManager.default.removeItem(at: old.store.folder)
            try FileManager.default.moveItem(at: away, to: old.store.folder)
            try await old.backup().sendDeletions()
        }
        let (result, new) = try await restored(old)
        #expect(result.madeAt == day)
        #expect(result.deletionsReplayed == 1)
        try expectSame(new, as: old.database)

        for round in 2..<4 { _ = try await old.backup().run(now: at(Double(round) * 60)) }
        #expect(try !old.database.hasDeletionsWaitingForBackup())
        #expect(try await !old.files().contains { $0.contains("/deletions/") })
    }

    @Test func aDeletionReachesABackupThatFinishedUnnoticedAndWasOutOfSight() async throws {
        let old = try OldMac()
        await #expect(throws: BackupStop.self) {
            _ = try await old.backup(to: DropsAfterManifestStore(inner: old.store)).run(now: day)
        }
        let away = old.root.appendingPathComponent("away", isDirectory: true)
        try FileManager.default.moveItem(at: old.store.folder, to: away)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        _ = try await old.backup().run(now: at(60))
        #expect(try old.database.hasDeletionsWaitingForBackup())
        await #expect(throws: HistoryBackupError.backupNotFound) {
            _ = try await old.backup().turnOff()
        }

        try FileManager.default.removeItem(at: old.store.folder)
        try FileManager.default.moveItem(at: away, to: old.store.folder)
        try await old.backup().sendDeletions()
        let (result, new) = try await restored(old)
        #expect(result.madeAt == day)
        #expect(result.deletionsReplayed == 1)
        try expectSame(new, as: old.database)
    }

    @Test func aBackupFromANewerRecallDoesNotHoldBackADeletion() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let keys = try RecoveryKeys(from: old.keys)
        let name = try #require(try await old.files().first { $0.hasSuffix("/manifest") })
        let url = old.store.folder.appendingPathComponent(name)
        try BackupManifest.open(Data(contentsOf: url), with: keys)
            .sealed(with: keys, version: 2).write(to: url)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        await #expect(throws: HistoryBackupError.madeByNewerRecall) {
            _ = try await old.backup().run(now: at(60))
        }
        #expect(try await old.files().contains { $0.contains("/deletions/") })
    }

    @Test func anUnfinishedPurgeDoesNotHoldBackADeletion() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        try old.database.markPurgePending()
        await #expect(throws: HistoryBackupError.deletionUnfinished) {
            _ = try await old.backup().run(now: at(60))
        }
        let (result, new) = try await restored(old)
        #expect(result.deletionsReplayed == 1)
        try expectSame(new, as: old.database)
    }

    @Test func aBackupRemovedWhileItsRecordsAreReadIsNotRestored() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        let vanishing = VanishingStore(inner: old.store, afterLists: 2)
        await #expect(throws: HistoryBackupError.backupReplaced) {
            _ = try await new.restore(from: vanishing).run(code: old.code)
        }
        #expect(new.isUntouched)
    }

    @Test func aDatabasePutBackInPlaceNeverReplaysNewerDeletions() async throws {
        let old = try OldMac(moments: 1)
        let folder = old.root.appendingPathComponent("rolled", isDirectory: true)
        let file = folder.appendingPathComponent("recall.db")
        func add(_ indexes: Range<Int>, to database: RecallDatabase) throws {
            for index in indexes {
                try database.moments.insert(
                    Moment(
                        timestamp: at(Double(index)),
                        appName: "Notes",
                        bundleID: "com.example.notes",
                        windowTitle: "Window \(index)",
                        text: "Harbor note \(index)",
                        source: .accessibility
                    )
                )
            }
        }
        let line: UUID
        let earlier: Data
        do {
            let database = try RecallDatabase.open(in: folder, keyStore: old.keys)
            try add(0..<20, to: database)
            _ = try await old.backup(from: database, in: folder).run(now: day)
            line = try database.backupLine().id
            try database.purgeDeletedContent()
        }
        earlier = try Data(contentsOf: file)
        do {
            let database = try RecallDatabase.open(in: folder, keyStore: old.keys)
            _ = try database.deleteRecords(from: at(10), to: forever)
            try await old.backup(from: database, in: folder).sendDeletions()
        }
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: file.path + suffix)
        }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: earlier)
        try handle.close()

        let database = try RecallDatabase.open(in: folder, keyStore: old.keys)
        try add(20..<30, to: database)
        _ = try await old.backup(from: database, in: folder).run(now: at(60))
        #expect(try database.backupLine().id != line)
        #expect(try await old.files().contains { $0.contains(line.uuidString) })
        let new = old.newMac()
        let result = try await new.restore(from: old.store)
            .run(code: old.code, choosing: try database.backupLine().id)
        #expect(result.deletionsReplayed == 0)
        #expect(try titles(in: new.open()) == Set((0..<30).map { "Window \($0)" }))
    }

    @Test func aPageThatKeptGrowingAfterTheBackupStaysDeleted() async throws {
        let old = try OldMac()
        var page = Moment(
            timestamp: at(1_000),
            appName: "Notes",
            bundleID: "com.example.notes",
            windowTitle: "Long page",
            text: "quokkaparade at first",
            source: .accessibility,
            updatedAt: at(1_480)
        )
        try old.database.moments.insert(page)
        try old.database.moments.insert(
            Moment(
                timestamp: at(1_100),
                appName: "Notes",
                bundleID: "com.example.notes",
                windowTitle: "Other window",
                text: "marmaladetrain stays",
                source: .accessibility,
                updatedAt: at(1_200)
            )
        )
        _ = try await old.backup().run(now: day)
        page.text += " and more later"
        page.updatedAt = at(2_200)
        try old.database.moments.update(page)
        _ = try old.database.deleteRecords(from: at(1_900), to: forever)
        #expect(try old.database.moments.search("quokkaparade").isEmpty)
        try await old.backup().sendDeletions()

        let (_, new) = try await restored(old)

        #expect(try new.moments.search("quokkaparade").isEmpty)
        #expect(try new.moments.search("marmaladetrain").count == 1)
        #expect(try new.moments.count() == old.database.moments.count())
    }

    @Test func deletionsStayUntilTheBackupTheyProtectIsRemoved() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        try await old.backup().sendDeletions()
        let source = try old.database.backupLine().id
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        let backup = try old.backup(from: database, in: new.folder)
        #expect(try await backup.run(now: at(60)).leftovers.isEmpty)

        let again = old.newMac("again")
        let result = try await again.restore(from: old.store)
            .run(code: old.code, choosing: source)
        #expect(result.deletionsReplayed == 1)
        try expectSame(try again.open(), as: old.database)

        try await backup.removeRestoredBackup()
        #expect(try await !old.files().contains { $0.contains(source.uuidString) })
    }

    @Test(arguments: [false, true])
    func copiedFoldersNeverOverwriteEachOthersDeletions(copyGoesFirst: Bool) async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let source = try old.database.backupLine().id
        let folder = old.root.appendingPathComponent("copied", isDirectory: true)
        try FileManager.default.copyItem(at: old.folder, to: folder)
        let copied = try RecallDatabase.open(in: folder, keyStore: old.keys)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        _ = try copied.deleteRecords(from: at(20), to: at(24))
        let backups = [try old.backup(), try old.backup(from: copied, in: folder)]
        for backup in copyGoesFirst ? backups.reversed() : backups {
            try await backup.sendDeletions()
        }
        let new = old.newMac()
        let result = try await new.restore(from: old.store)
            .run(code: old.code, choosing: source)
        #expect(result.deletionsReplayed == 2)
        let left = try titles(in: new.open())
        #expect(left.isDisjoint(with: ["Window 3", "Window 5", "Window 20", "Window 23"]))
        #expect(left.isSuperset(of: ["Window 6", "Window 19", "Window 24"]))
    }

    @Test func aSharedLineIsLeftInsteadOfOverwritten() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let line = try old.database.backupLine()
        let keys = try RecoveryKeys(from: old.keys)
        let theirs = BackupDeletion(
            line: line.id,
            number: 1,
            start: at(30).timeIntervalSince1970,
            end: at(33).timeIntervalSince1970
        )
        let names = try old.names()
        let file = old.root.appendingPathComponent("theirs")
        try theirs.sealed(with: keys).write(to: file)
        try await old.store.put(file, as: names.deletion(theirs))
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        try await old.backup().sendDeletions()

        #expect(try old.database.backupLine().id != line.id)
        let new = old.newMac()
        let result = try await new.restore(from: old.store)
            .run(code: old.code, choosing: line.id)
        #expect(result.deletionsReplayed == 2)
        let left = try titles(in: new.open())
        #expect(left.isDisjoint(with: ["Window 4", "Window 31"]))
    }

    @Test func aDamagedRecordFromAnotherHistoryBlocksNothing() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        _ = try database.deleteRecords(from: at(3), to: at(6))
        try await old.backup(from: database, in: new.folder).sendDeletions()
        _ = try await old.backup().run(now: at(60))
        let name = try #require(try await old.files().first { $0.contains("/deletions/") })
        try old.damage(name) { $0[20] ^= 1 }
        let (result, again) = try await restored(old, "again")
        #expect(result.deletionsReplayed == 0)
        try expectSame(again, as: old.database)
    }

    @Test func aDeletionSentDuringTheDownloadStillCounts() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        var restore = new.restore(from: old.store)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        let late = try #require(try old.database.deletionsWaitingForBackup().first)
        let sealed = try late.sealed(with: RecoveryKeys(from: old.keys))
        let target = old.store.folder.appendingPathComponent(try old.names().deletion(late))
        restore.reached = { step in
            guard step == .checked else { return }
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try sealed.write(to: target)
        }
        #expect(try await restore.run(code: old.code).deletionsReplayed == 1)
        try expectSame(try new.open(), as: old.database)
    }

    @Test func automaticCleanupIsNotTreatedAsADeletion() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let deleted = try old.database.deleteRecords(
            from: .distantPast,
            to: at(10),
            automatic: true
        )
        #expect(deleted.moments > 0 && !deleted.backupRemovalPending)
        try await old.backup().sendDeletions()
        let (result, new) = try await restored(old)
        #expect(result.deletionsReplayed == 0)
        #expect(try new.moments.count() == 40)
    }

    @Test func deletionsReplayOnABackupFromAnOlderRecall() async throws {
        let old = try OldMac(moments: 1)
        let keys = try RecoveryKeys(from: old.keys)
        let schema = Schema.latestVersion - 1
        let file = old.root.appendingPathComponent("older.db")
        let line: BackupLine
        do {
            let older = try Database(url: file, key: keys.database)
            try Schema.migrate(older, steps: Array(Schema.migrations.prefix(schema)))
            try older.execute(
                """
                INSERT INTO transcript_segments(stream, started_at, ended_at, text)
                    VALUES ('mic', 10, 15, 'pelicanwords removed'), ('mic', 50, 55, 'heronwords kept');
                """
            )
            try BackupLine.start(in: older, at: file)
            line = try #require(try BackupLine.read(from: older))
        }
        let names = BackupNames(owner: keys.fingerprint, line: line.id)
        let data = try Data(contentsOf: file)
        let manifest = BackupManifest(
            id: UUID(),
            line: line.id,
            number: 1,
            madeAt: day,
            schema: schema,
            deletions: 0,
            parts: [.init(bytes: data.count, sha256: Data(SHA256.hash(data: data)))],
            settings: nil
        )
        let deletion = BackupDeletion(line: line.id, number: 1, start: 8, end: 20)
        let files = [
            (names.part(0, of: manifest.id), data),
            (names.manifest(manifest.id), try manifest.sealed(with: keys)),
            (names.keys(UUID()), old.locked),
            (names.deletion(deletion), try deletion.sealed(with: keys)),
        ]
        for (name, content) in files {
            try content.write(to: file)
            try await old.store.put(file, as: name)
        }
        let (result, new) = try await restored(old)
        #expect(result.deletionsReplayed == 1)
        #expect(try new.transcripts.search("pelicanwords").isEmpty)
        #expect(try new.transcripts.search("heronwords").count == 1)
        #expect(try new.schemaVersion() == Schema.latestVersion)
        let left = try FileManager.default.contentsOfDirectory(
            atPath: old.root.appendingPathComponent("new").path
        )
        #expect(!left.contains { $0.contains("-backup-2") })
    }

    @Test func aDeletionOnTheNewMacCountsBeforeItsFirstBackup() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(1), to: at(2))
        try await old.backup().sendDeletions()
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        #expect(try database.deleteRecords(from: at(8), to: at(12)).backupRemovalPending)
        try await old.backup(from: database, in: new.folder).sendDeletions()

        let (result, third) = try await restored(old, "third")

        #expect(result.deletionsReplayed == 2)
        try expectSame(third, as: database)
        let backup = try old.backup(from: database, in: new.folder)
        _ = try await backup.run(now: at(60))
        try await backup.removeRestoredBackup()
        _ = try await backup.run(now: at(90))
        #expect(try await !old.files().contains { $0.contains("/deletions/") })
        #expect(try await old.files().count { $0.hasSuffix("/manifest") } == 1)
        let (last, fourth) = try await restored(old, "fourth")
        #expect(last.deletionsReplayed == 0)
        try expectSame(fourth, as: database)
    }

    @Test func aSeparateMacsDeletionsNeverTouchThisHistory() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        _ = try await old.backup().run(now: at(60))
        _ = try await old.backup(from: database, in: new.folder).run(now: at(90))
        _ = try database.deleteRecords(from: at(0), to: forever)
        try await old.backup(from: database, in: new.folder).sendDeletions()

        let again = old.newMac("again")
        let restore = again.restore(from: old.store)
        let choice = try #require(
            try await restore.choices(code: old.code).first { $0.madeAt == at(60) }
        )
        let result = try await restore.run(code: old.code, choosing: choice.id)
        #expect(result.deletionsReplayed == 0)
        try expectSame(try again.open(), as: old.database)
    }

    @Test func deletingClearsACopyLeftBehindByACrash() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let staging = old.folder.appendingPathComponent("backup-staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: old.folder.appendingPathComponent("recall.db"),
            to: staging.appendingPathComponent("recall.db")
        )
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test func aDamagedRecordInTheStoreIsSentAgain() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        try await old.backup().sendDeletions()
        let name = try #require(try await old.files().first { $0.contains("/deletions/") })
        try old.damage(name) { $0[20] ^= 1 }
        try await old.backup().sendDeletions()
        #expect(try await restored(old).result.deletionsReplayed == 1)
    }

    @Test func aCommandLineDeletionIsRecordedToo() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        #expect(try other.deleteRecords(from: at(3), to: at(6)).backupRemovalPending)
        try await old.backup().sendDeletions()
        let (result, new) = try await restored(old)
        #expect(result.deletionsReplayed == 1)
        try expectSame(new, as: old.database)
    }
}

private actor DeletingStore: BackupStore {
    let inner: FolderBackupStore
    let database: RecallDatabase
    let trigger: String
    let refused: String?
    private var deleted = false

    init(
        inner: FolderBackupStore,
        database: RecallDatabase,
        when trigger: String,
        refusing refused: String? = nil
    ) {
        self.inner = inner
        self.database = database
        self.trigger = trigger
        self.refused = refused
    }

    func list() async throws -> [BackupFile] { try await inner.list() }

    func put(_ file: URL, as name: String) async throws {
        if let refused, name.contains(refused) { throw BackupStop.now }
        try await inner.put(file, as: name)
        if name.contains(trigger), !deleted {
            deleted = true
            _ = try database.deleteRecords(from: at(10), to: at(20))
        }
    }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws { try await inner.delete(name) }
}

private struct KeepsHistoryStore: BackupStore {
    let inner: FolderBackupStore

    func list() async throws -> [BackupFile] { try await inner.list() }

    func put(_ file: URL, as name: String) async throws { try await inner.put(file, as: name) }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws {
        guard !name.contains("/history/") else { throw BackupStop.now }
        try await inner.delete(name)
    }
}

private actor DropsAfterManifestStore: BackupStore {
    let inner: FolderBackupStore
    private var dropped = false

    init(inner: FolderBackupStore) { self.inner = inner }

    func list() async throws -> [BackupFile] {
        guard !dropped else { throw BackupStop.now }
        return try await inner.list()
    }

    func put(_ file: URL, as name: String) async throws {
        try await inner.put(file, as: name)
        if name.hasSuffix("/manifest") { dropped = true }
    }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws { try await inner.delete(name) }
}

private actor VanishingStore: BackupStore {
    let inner: FolderBackupStore
    private var left: Int

    init(inner: FolderBackupStore, afterLists lists: Int) {
        self.inner = inner
        left = lists
    }

    func list() async throws -> [BackupFile] {
        let files = try await inner.list()
        guard left > 0 else { return files.filter { !$0.name.contains("/history/") } }
        left -= 1
        return files
    }

    func put(_ file: URL, as name: String) async throws { try await inner.put(file, as: name) }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws { try await inner.delete(name) }
}
