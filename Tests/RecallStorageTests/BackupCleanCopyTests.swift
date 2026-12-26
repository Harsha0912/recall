import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let day = backupDay
private let oldWord = "vexquorbalintide"
private let newWord = "zqvorbexlumnatic"

private func filler(_ index: Int) -> String {
    (0..<150).map { "word\((index * 7_919 + $0 * 104_729) % 90_000)" }.joined(separator: " ")
}

private func leaveDeletedText(in old: OldMac) throws {
    let database = old.database
    try database.database.execute("PRAGMA secure_delete = OFF")
    for index in 0..<40 {
        try database.moments.insert(
            makeMoment("\(oldWord) note \(filler(index))", at: 1_700_000_000 + Double(index))
        )
    }
    _ = try database.purgeDeletedContent()
    try database.moments.insert(makeMoment("\(newWord) \(filler(99))", at: 1_700_000_100))
    try database.moments.delete(
        from: Date(timeIntervalSince1970: 1_699_999_999),
        to: Date(timeIntervalSince1970: 1_700_001_000)
    )
    try database.database.execute("DROP TABLE free_pages_scrubbed")
    try database.database.execute("PRAGMA secure_delete = ON")
}

private func pages(with word: String, in file: URL, _ old: OldMac) throws -> Int {
    let key = try #require(try old.keys.readKey(named: .database))
    let found = try PageScanner(key: key).pagesContaining(word, databaseURL: file)
    return found.database + found.wal
}

private func safetyCopies(_ old: OldMac) -> [URL] {
    DatabaseUpgrade.backups(in: old.folder).map { old.folder.appendingPathComponent($0.name) }
}

@Suite struct BackupCleanCopyTests {
    @Test func deletedTextLeftInTheFileReachesNoCopy() async throws {
        let old = try OldMac()
        try leaveDeletedText(in: old)
        let file = old.folder.appendingPathComponent(RecallDatabase.fileName)
        let before = try [oldWord, newWord].map { try pages(with: $0, in: file, old) }
        #expect(before.allSatisfy { $0 > 0 })

        _ = try await old.backup().run(now: day)

        let copy = try #require(safetyCopies(old).first)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let restored = new.folder.appendingPathComponent(RecallDatabase.fileName)
        for word in [oldWord, newWord] {
            #expect(try pages(with: word, in: copy, old) == 0)
            #expect(try pages(with: word, in: restored, old) == 0)
        }
        #expect(try [oldWord, newWord].map { try pages(with: $0, in: file, old) } == before)
        #expect(try !Schema.hasTable("free_pages_scrubbed", in: old.database.database))
        try expectSame(try new.open(), as: old.database)

        let back = old.root.appendingPathComponent("back", isDirectory: true)
        try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: copy,
            to: back.appendingPathComponent(RecallDatabase.fileName)
        )
        try expectSame(try RecallDatabase.open(in: back, keyStore: old.keys), as: old.database)
    }

    @Test(arguments: [false, true])
    func withoutRoomToCleanTheBackupWaits(hasBackup: Bool) async throws {
        let old = try OldMac()
        try leaveDeletedText(in: old)
        if hasBackup { _ = try await old.backup().run(now: day) }
        let files = try await old.files()
        let copies = safetyCopies(old)
        var backup = try old.backup()
        let size = try EncryptedFileStore.size(
            of: old.folder.appendingPathComponent(RecallDatabase.fileName)
        )
        let free = RecallDatabase.spaceLeftFree + Int64(size)
        backup.freeBytes = { _ in free }

        do {
            _ = try await backup.run(now: day.addingTimeInterval(60))
            Issue.record("The backup went ahead")
        } catch HistoryBackupError.noRoomToClean(let needed, let available) {
            #expect(needed > available && available == free)
        }

        #expect(try await old.files() == files)
        #expect(safetyCopies(old) == copies)
        #expect(try Schema.hasTable("backup_line", in: old.database.database) == hasBackup)
        let left = try FileManager.default.contentsOfDirectory(atPath: old.folder.path)
        #expect(!left.contains("backup-staging"))
        _ = try await old.backup().run(now: day.addingTimeInterval(120))
        #expect(safetyCopies(old).count == 1)
    }

    @Test func wordsLeftInTheSearchIndexReachNoCopy() async throws {
        let old = try OldMac()
        let database = old.database
        let index = Schema.searchIndexes[0]
        func wipeIndex(_ isOn: Bool) throws {
            try database.database.execute(
                "INSERT INTO \(index)(\(index), rank) VALUES ('secure-delete', \(isOn ? 1 : 0))"
            )
        }
        try wipeIndex(false)
        for number in 0..<40 {
            try database.moments.insert(
                makeMoment("\(newWord) \(filler(number))", at: 1_700_000_000 + Double(number))
            )
        }
        try database.moments.delete(
            from: Date(timeIntervalSince1970: 1_699_999_999),
            to: Date(timeIntervalSince1970: 1_700_001_000)
        )
        try wipeIndex(true)
        func rows(in database: Database) throws -> Int {
            let find = try database.prepare(
                "SELECT count(*) FROM \(index)_data WHERE instr(block, CAST(? AS BLOB)) > 0"
            )
            try find.bind(newWord, at: 1)
            _ = try find.step()
            return find.int(at: 0)
        }
        #expect(try database.moments.search(newWord).isEmpty)
        let before = try rows(in: database.database)
        #expect(before > 0)

        _ = try await old.backup().run(now: day)

        let key = try #require(try old.keys.readKey(named: .database))
        let copy = try Database(url: try #require(safetyCopies(old).first), key: key)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        #expect(try rows(in: copy) == 0)
        #expect(try rows(in: try new.open().database) == 0)
        #expect(try rows(in: database.database) == before)
    }

    @Test func aStoreThatCannotBeReachedLeavesNoSafetyCopies() async throws {
        let old = try OldMac()
        for minute in 0..<2 {
            let away = FailingStore(inner: old.store, calls: Calls(0))
            await #expect(throws: BackupStop.self) {
                _ = try await old.backup(to: away)
                    .run(now: day.addingTimeInterval(Double(minute) * 60))
            }
            #expect(try DatabaseUpgrade.listBackups(in: old.folder).isEmpty)
            #expect(try !Schema.hasTable("backup_line", in: old.database.database))
        }
        _ = try await old.backup().run(now: day.addingTimeInterval(120))
        #expect(safetyCopies(old).count == 1)
    }

    @Test func aDeletionWhileTheUploadCopyIsCleanedStopsItAndIsSent() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let files = try await old.files()
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        var backup = try old.backup()
        backup.reached = { step in
            #expect(step != .copyRebuilt)
            guard step == .indexesRewritten else { return }
            _ = try other.deleteRecords(from: day, to: day.addingTimeInterval(5))
        }
        await #expect(throws: HistoryBackupError.deletedMeanwhile) {
            _ = try await backup.run(now: day.addingTimeInterval(60))
        }
        #expect(try await Set(old.files()).isStrictSuperset(of: files))
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        try expectSame(try new.open(), as: old.database)
    }

    @Test func anEmptyReservedNameIsNotListedAsACopy() throws {
        let old = try OldMac()
        let expired = day.addingTimeInterval(-8 * 86_400)
        for date in [day, expired] {
            let name = "recall.db-backup-" + DatabaseUpgrade.stamp(date)
            try Data().write(to: old.folder.appendingPathComponent(name))
        }
        #expect(DatabaseUpgrade.backups(in: old.folder).isEmpty)
        #expect(try !DatabaseUpgrade.hasBackupFiles(in: old.folder))
        #expect(DatabaseUpgrade.expiredBackups(in: old.folder, now: day).count == 1)
        #expect(
            DatabaseUpgrade.expiredBackups(in: old.folder, now: day) { _ in true }.count == 1
        )
        let deleted = try old.database.deleteRecords(from: day, to: day.addingTimeInterval(5))
        #expect(deleted.backups.isEmpty && deleted.backupErrors.isEmpty)
        #expect(try DatabaseUpgrade.listBackups(in: old.folder).isEmpty)

        let journal = "recall.db-backup-" + DatabaseUpgrade.stamp(day) + "-wal"
        try Data([1]).write(to: old.folder.appendingPathComponent(journal))
        #expect(try DatabaseUpgrade.hasBackupFiles(in: old.folder))
    }

    @Test func theFirstBackupNeedsRoomForTheSafetyCopyToo() async throws {
        let old = try OldMac()
        let file = old.folder.appendingPathComponent(RecallDatabase.fileName)
        try old.database.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        let size = try Int64(EncryptedFileStore.size(of: file))
        let free = RecallDatabase.spaceLeftFree + size * 5 / 2
        var backup = try old.backup()
        backup.freeBytes = { _ in free }
        do {
            _ = try await backup.run(now: day)
            Issue.record("The first backup went on without room for its safety copy")
        } catch HistoryBackupError.noRoomToClean(let needed, let available) {
            #expect(needed > available)
            #expect(available == free)
        }
        #expect(safetyCopies(old).isEmpty)

        _ = try await old.backup().run(now: day)
        _ = try await backup.run(now: day.addingTimeInterval(60))
        #expect(safetyCopies(old).count == 1)
    }

    @Test func aDamagedRebuildIsNotBlamedOnTheHistory() async throws {
        let old = try OldMac()
        let clean = old.folder.appendingPathComponent("backup-staging/safety-copy-clean")
        var backup = try old.backup()
        backup.reached = { step in
            guard step == .copyRebuilt else { return }
            var bytes = try Data(contentsOf: clean)
            bytes[bytes.count / 2] ^= 1
            try bytes.write(to: clean)
        }
        await #expect(throws: HistoryBackupError.copyNotClean) {
            _ = try await backup.run(now: day)
        }
        #expect(safetyCopies(old).isEmpty)
        #expect(try !Schema.hasTable("backup_line", in: old.database.database))
    }

    @Test func aDeletionStillBeingScrubbedIsSentWhenItStopsTheUpload() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let files = try await old.files()
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        var backup = try old.backup()
        backup.reached = { step in
            guard step == .indexesRewritten else { return }
            _ = try other.deleteRecords(from: day, to: day.addingTimeInterval(5))
            try other.markPurgePending()
        }
        await #expect(throws: HistoryBackupError.deletionUnfinished) {
            _ = try await backup.run(now: day.addingTimeInterval(60))
        }
        #expect(try await Set(old.files()).isStrictSuperset(of: files))
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        #expect(try new.open().moments.count() == old.database.moments.count())
    }

    @Test func aDeletionStillBeingScrubbedIsSentWhenItComesDuringTheFirstSend() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: day, to: day.addingTimeInterval(5))
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        let store = DeletesDuringPutStore(inner: old.store) {
            _ = try other.deleteRecords(
                from: day.addingTimeInterval(10),
                to: day.addingTimeInterval(15)
            )
            try other.markPurgePending()
        }
        await #expect(throws: HistoryBackupError.deletionUnfinished) {
            _ = try await old.backup(to: store).run(now: day.addingTimeInterval(60))
        }
        #expect(try await old.files().filter { $0.contains("/deletions/") }.count == 2)
        let new = old.newMac()
        let result = try await new.restore(from: old.store).run(code: old.code)
        #expect(result.deletionsReplayed == 2)
        try expectSame(try new.open(), as: old.database)
    }

    @Test func aDeletionIsSentWhenTheUploadStopsForLackOfRoom() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        var backup = try old.backup()
        backup.freeBytes = { _ in
            _ = try? other.deleteRecords(from: day, to: day.addingTimeInterval(5))
            return 0
        }
        do {
            _ = try await backup.run(now: day.addingTimeInterval(60))
            Issue.record("The backup went on without room")
        } catch HistoryBackupError.noRoomToClean {}
        let new = old.newMac()
        let result = try await new.restore(from: old.store).run(code: old.code)
        #expect(result.deletionsReplayed == 1)
        try expectSame(try new.open(), as: old.database)
    }

    @Test func onlyAnUnusedSafetyCopyIsRemoved() async throws {
        let old = try OldMac()
        func copy(in folder: URL) throws -> SafetyCopy {
            let name = "recall.db-backup-" + DatabaseUpgrade.stamp(day)
            let url = folder.appendingPathComponent(name)
            try Data("kept".utf8).write(to: url)
            return try SafetyCopy(at: url, named: url)
        }
        let unused = try copy(in: old.folder)
        try old.database.removeIfUnused(unused)
        #expect(!unused.isStillThere)

        _ = try await old.backup().run(now: day.addingTimeInterval(60))
        let used = try copy(in: old.folder)
        try old.database.removeIfUnused(used)
        #expect(used.isStillThere)
    }

    @Test func aDamagedHistoryKeepsItsSafetyCopy() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let folder = old.root.appendingPathComponent("damaged", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(RecallDatabase.fileName)
        let key = try RecoveryKeys(from: old.keys).database
        _ = try old.database.copyForBackup(to: file, key: key, freeBytes: plentyOfSpace)
        let (page, size) = try {
            let database = try Database(url: file, key: key, exclusive: true)
            let root = try database.prepare(
                "SELECT rootpage FROM sqlite_master WHERE name = 'backup_line'"
            )
            let bytes = try database.prepare("PRAGMA page_size")
            _ = try #require(try root.step() && bytes.step())
            return (Int(root.int64(at: 0)), Int(bytes.int64(at: 0)))
        }()
        var bytes = try Data(contentsOf: file)
        bytes[(page - 1) * size + size / 2] ^= 1
        try bytes.write(to: file)

        let damaged = try RecallDatabase.open(in: folder, keyStore: old.keys)
        let url = folder.appendingPathComponent("recall.db-backup-" + DatabaseUpgrade.stamp(day))
        try Data("kept".utf8).write(to: url)
        let copy = try SafetyCopy(at: url, named: url)
        #expect(throws: HistoryBackupError.tablesDamaged) { try damaged.removeIfUnused(copy) }
        #expect(copy.isStillThere)
    }

    @Test(arguments: [HistoryBackup.Step.nameReserved, .copySettled])
    func aDeletionWhileTheSafetyCopyIsCleanedDropsIt(step: HistoryBackup.Step) async throws {
        let old = try OldMac()
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        var backup = try old.backup()
        backup.reached = {
            if step == .nameReserved { #expect($0 != .copyRebuilt) }
            guard $0 == step else { return }
            _ = try other.deleteRecords(from: day, to: day.addingTimeInterval(5))
        }
        await #expect(throws: HistoryBackupError.deletedMeanwhile) {
            _ = try await backup.run(now: day)
        }
        #expect(safetyCopies(old).isEmpty)
        #expect(try !Schema.hasTable("backup_line", in: old.database.database))
        #expect(try await old.files().isEmpty)
        #expect(try !old.database.hasPendingBackupRemoval())

        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        try expectSame(try new.open(), as: old.database)
    }

    @Test func aDeletionStillBeingScrubbedDropsTheSafetyCopy() async throws {
        let old = try OldMac()
        let database = old.database
        var backup = try old.backup()
        backup.reached = { if $0 == .copySettled { try database.markPurgePending() } }
        await #expect(throws: HistoryBackupError.deletionUnfinished) {
            _ = try await backup.run(now: day)
        }
        #expect(safetyCopies(old).isEmpty)
        #expect(try !Schema.hasTable("backup_line", in: database.database))
    }

    @Test func aDiscardedVideoReachesNoCopy() async throws {
        let old = try OldMac()
        let file = MediaFolder(dataDirectory: old.folder)
            .newRelativePath(kind: .video, date: day, fileExtension: "mp4")
        _ = try old.database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: file,
                startedAt: day,
                endedAt: day.addingTimeInterval(30),
                bytes: 9,
                width: 64,
                height: 36
            ),
            frames: [PendingFrame(capturedAt: day, offsetMilliseconds: 0)]
        )
        let name = try #require(WitnessName(file))
        let markers = old.folder.appendingPathComponent(DiscardedVideo.folderName)
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try Data().write(to: markers.appendingPathComponent("\(name.day).\(name.id)"))
        #expect(try old.database.mediaFilePaths().contains(file))
        #expect(try DiscardedVideo(dataDirectory: old.folder).files() == [file])

        _ = try await old.backup().run(now: day)

        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let key = try #require(try old.keys.readKey(named: .database))
        let copy = try Database(url: try #require(safetyCopies(old).first), key: key)
        for database in [copy, try new.open().database] {
            let rows = try database.prepare("SELECT file FROM video_segments")
            var files: [String] = []
            while try rows.step() { files.append(rows.string(at: 0) ?? "") }
            #expect(files.count == 4 && !files.contains(file))
            let frames = try database.prepare("SELECT count(*) FROM frames")
            #expect(try frames.step() && frames.int(at: 0) == 0)
        }
        #expect(try old.database.mediaFilePaths().contains(file))
    }

    @Test func onlyAnEmptyReservedNameIsCleared() async throws {
        let old = try OldMac()
        let names = [1.0, 2].map {
            old.folder.appendingPathComponent(
                "recall.db-backup-" + DatabaseUpgrade.stamp(day.addingTimeInterval(-$0 * 60))
            )
        }
        try Data().write(to: names[0])
        try Data("kept".utf8).write(to: names[1])
        _ = try await old.backup().run(now: day)
        #expect(!FileManager.default.fileExists(atPath: names[0].path))
        #expect(try Data(contentsOf: names[1]) == Data("kept".utf8))
        #expect(safetyCopies(old).count == 2)
    }
}

private actor DeletesDuringPutStore: BackupStore {
    let inner: FolderBackupStore
    private var interruption: (@Sendable () throws -> Void)?

    init(inner: FolderBackupStore, _ interruption: @escaping @Sendable () throws -> Void) {
        self.inner = inner
        self.interruption = interruption
    }

    func list() async throws -> [BackupFile] { try await inner.list() }

    func put(_ file: URL, as name: String) async throws {
        try interruption?()
        interruption = nil
        try await inner.put(file, as: name)
    }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws { try await inner.delete(name) }
}
