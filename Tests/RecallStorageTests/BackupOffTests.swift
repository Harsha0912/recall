import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing
import os

@testable import RecallStorage

private let day = backupDay
private let tables = ["backup_line", "backup_started", "backup_deletions"]

private func tableCount(_ database: RecallDatabase) throws -> Int {
    try tables.count { try Schema.hasTable($0, in: database.database) }
}

@Suite struct BackupOffTests {
    @Test func turningOffRemovesTheBackupAndThenTheTables() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        _ = try old.database.deleteRecords(from: day, to: day.addingTimeInterval(5))
        try await old.backup().sendDeletions()
        let moments = try old.database.moments.count()
        let version = try old.database.schemaVersion()

        #expect(try await old.backup().turnOff() == 0)

        #expect(try await old.files().isEmpty)
        #expect(try tableCount(old.database) == 0)
        #expect(try old.database.moments.count() == moments)
        #expect(try old.database.schemaVersion() == version)
        let later = day.addingTimeInterval(10)
        let deleted = try old.database.deleteRecords(
            from: later,
            to: later.addingTimeInterval(5)
        )
        #expect(!deleted.backupRemovalPending)
        #expect(try tableCount(old.database) == 0)
    }

    @Test func turningBackOnReplacesItsOwnSafetyCopyAndKeepsAnUpgradeCopy() async throws {
        let old = try OldMac()
        let hour: TimeInterval = 3_600
        func copy(_ date: Date) -> URL {
            old.folder.appendingPathComponent("recall.db-backup-" + DatabaseUpgrade.stamp(date))
        }
        _ = try await old.backup().run(now: day)
        #expect(SafetyCopy.names(in: old.folder) == [copy(day).lastPathComponent])
        try FileManager.default.copyItem(at: copy(day), to: copy(day - hour))
        #expect(!SafetyCopy.isMarked(copy(day - hour)))
        #expect(try await old.backup().turnOff() == 0)
        let away = FailingStore(inner: old.store, calls: Calls(0))
        await #expect(throws: BackupStop.self) {
            _ = try await old.backup(to: away).run(now: day.addingTimeInterval(30))
        }
        #expect(DatabaseUpgrade.backups(in: old.folder).map(\.date) == [day - hour, day])

        _ = try await old.backup().run(now: day.addingTimeInterval(60))

        #expect(
            DatabaseUpgrade.backups(in: old.folder).map(\.date)
                == [day - hour, day.addingTimeInterval(60)]
        )
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        try expectSame(try new.open(), as: old.database)
    }

    @Test func turningOffWhatWasNeverOnChangesNothing() async throws {
        let old = try OldMac()
        let before = try FileManager.default.contentsOfDirectory(atPath: old.folder.path)
        let store = FailingStore(inner: old.store, calls: Calls(1))
        #expect(try await old.backup(to: store).turnOff() == 0)
        let after = try FileManager.default.contentsOfDirectory(atPath: old.folder.path)
        #expect(Set(after).subtracting(before) == ["recall-backup.lock"])
        #expect(Set(before).isSubset(of: after))
        #expect(try tableCount(old.database) == 0)
    }

    @Test func turningOffWaitsForAFirstBackupThatHasNoTablesYet() async throws {
        let old = try OldMac()
        let running = try BackupStaging(in: old.folder)
        await #expect(throws: HistoryBackupError.anotherIsRunning) {
            _ = try await old.backup().turnOff()
        }
        running.finish()
        #expect(try await old.backup().turnOff() == 0)
    }

    @Test func theTablesStayUntilTheBackupIsGone() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        var failures = 0
        while true {
            let store = FailingStore(inner: old.store, calls: Calls(failures))
            do {
                #expect(try await old.backup(to: store).turnOff() == 0)
                break
            } catch HistoryBackupError.backupNotFound {
                #expect(try await !old.files().contains { $0.contains("/history/") })
                #expect(try tableCount(old.database) == 3)
                #expect(try await old.backup().turnOff(evenIfNotFound: true) == 0)
                break
            } catch {
                #expect(try tableCount(old.database) == 3)
            }
            failures += 1
            try #require(failures < 100)
        }
        #expect(failures > 2)
        #expect(try tableCount(old.database) == 0)
        #expect(try await old.files().isEmpty)
    }

    @Test func aBackupThatIsOutOfSightKeepsTheTables() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let away = old.root.appendingPathComponent("unplugged", isDirectory: true)
        try FileManager.default.moveItem(at: old.store.folder, to: away)
        await #expect(throws: HistoryBackupError.backupNotFound) {
            _ = try await old.backup().turnOff()
        }
        #expect(try tableCount(old.database) == 3)

        try FileManager.default.moveItem(at: away, to: old.store.folder)
        #expect(try await old.backup().turnOff() == 0)
        #expect(try await old.files().isEmpty)
        #expect(try tableCount(old.database) == 0)
    }

    @Test(arguments: [0, 1, 2])
    func aDiskThatIsUnpluggedPartwayKeepsTheTables(deletes: Int) async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let away = old.root.appendingPathComponent("unplugged", isDirectory: true)
        let store = UnpluggedStore(inner: old.store, away: away, afterDeletes: deletes)
        await #expect(throws: HistoryBackupError.cannotRemoveOldFiles) {
            _ = try await old.backup(to: store).turnOff()
        }
        #expect(try tableCount(old.database) == 3)
        #expect(FileManager.default.fileExists(atPath: away.path))

        try FileManager.default.moveItem(at: away, to: old.store.folder)
        #expect(try await old.backup().turnOff() == 0)
        #expect(try await old.files().isEmpty)
        #expect(try tableCount(old.database) == 0)
    }

    @Test func aDiskUnpluggedAfterTheLastFileDoesNotHideAnotherBackup() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let own = try await old.files().count
        let other = try OldMac(moments: 3)
        _ = try await other.backup(to: old.store).run(now: day)
        let away = old.root.appendingPathComponent("unplugged", isDirectory: true)
        let store = UnpluggedStore(inner: old.store, away: away, afterDeletes: own)
        await #expect(throws: POSIXError.self) {
            _ = try await old.backup(to: store).turnOff()
        }
        #expect(try tableCount(old.database) == 3)

        try FileManager.default.moveItem(at: away, to: old.store.folder)
        await #expect(throws: HistoryBackupError.backupNotFound) {
            _ = try await old.backup().turnOff()
        }
        #expect(try await old.backup().turnOff(evenIfNotFound: true) == 1)
        #expect(try tableCount(old.database) == 0)
        _ = try await other.newMac().restore(from: old.store).run(code: other.code)
    }

    @Test func aLostDiskCanBeLeftBehind() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let away = old.root.appendingPathComponent("lost", isDirectory: true)
        try FileManager.default.moveItem(at: old.store.folder, to: away)
        await #expect(throws: HistoryBackupError.backupNotFound) {
            _ = try await old.backup().turnOff()
        }
        #expect(try tableCount(old.database) == 3)
        #expect(try await old.backup().turnOff(evenIfNotFound: true) == 0)
        #expect(try tableCount(old.database) == 0)
        _ = try await old.newMac().restore(from: FolderBackupStore(folder: away))
            .run(code: old.code)
    }

    @Test func turningOffWorksWhenTheStoreWasNeverMade() async throws {
        let old = try OldMac()
        var backup = try old.backup()
        backup.reached = { step in if step == .tablesSaved { throw BackupStop.now } }
        await #expect(throws: BackupStop.now) { _ = try await backup.run(now: day) }
        #expect(try tableCount(old.database) == 3)
        #expect(DatabaseUpgrade.backups(in: old.folder).count == 1)
        #expect(!FileManager.default.fileExists(atPath: old.store.folder.path))
        #expect(try await old.backup().turnOff() == 0)
        #expect(try tableCount(old.database) == 0)
    }

    @Test func aFailedUploadIsNotAskedAboutAfterTheNextBackup() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        await #expect(throws: BackupStop.self) {
            _ = try await old.backup(to: NoPartsStore(inner: old.store))
                .run(now: day.addingTimeInterval(60))
        }
        #expect(try old.database.startedBackups().count == 2)
        _ = try await old.backup().run(now: day.addingTimeInterval(120))
        #expect(try old.database.startedBackups().count == 1)
        #expect(try await old.backup().turnOff() == 0)
        #expect(try await old.files().isEmpty)
    }

    @Test func turningOffDuringTheFirstUploadAsksNothing() async throws {
        let old = try OldMac()
        await #expect(throws: BackupStop.self) {
            _ = try await old.backup(to: NoPartsStore(inner: old.store)).run(now: day)
        }
        #expect(try old.database.startedBackups().count == 1)
        #expect(try await old.backup().turnOff() == 0)
        #expect(try await old.files().isEmpty)
        #expect(try tableCount(old.database) == 0)
    }

    @Test func nothingIsRemovedWhileOneOfTwoBackupsIsOutOfSight() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let away = old.root.appendingPathComponent("unplugged", isDirectory: true)
        try FileManager.default.moveItem(at: old.store.folder, to: away)
        _ = try await old.backup().run(now: day.addingTimeInterval(60))
        let files = try await old.files()
        await #expect(throws: HistoryBackupError.backupNotFound) {
            _ = try await old.backup().turnOff()
        }
        #expect(try await old.files() == files)
        #expect(try await old.backup().turnOff(evenIfNotFound: true) == 0)
        #expect(try await old.files().isEmpty)
        #expect(try tableCount(old.database) == 0)
    }

    @Test func aRestoredMacDoesNotMissItsSource() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        _ = try await old.backup().run(now: day.addingTimeInterval(60))
        let backup = try old.backup(from: database, in: new.folder)
        #expect(try await backup.turnOff() == 1)
        #expect(try tableCount(database) == 0)
    }

    @Test func aCopyThatADeletionIsAboutToRemoveDoesNotCount() async throws {
        let old = try OldMac()
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        let folder = old.folder
        let store = InterruptedStore(inner: old.store) {
            try other.inTransaction {
                _ = try other.moments.delete(from: day, to: day.addingTimeInterval(5))
                try BackupRetirement.enqueue(in: other.database, directory: folder)
            }
        }
        await #expect(throws: HistoryBackupError.deletedMeanwhile) {
            _ = try await old.backup(to: store).run(now: day)
        }
        #expect(try tableCount(old.database) == 0)
        #expect(DatabaseUpgrade.backups(in: folder).isEmpty)
        await #expect(throws: HistoryBackupError.deletionUnfinished) {
            _ = try await old.backup().run(now: day.addingTimeInterval(60))
        }
        #expect(try tableCount(old.database) == 0)

        _ = try BackupRetirement.finish(in: other.database, directory: folder)
        #expect(DatabaseUpgrade.backups(in: folder).isEmpty)
        _ = try await old.backup().run(now: day.addingTimeInterval(120))
        #expect(DatabaseUpgrade.backups(in: folder).count == 1)
        #expect(try tableCount(old.database) == 3)
    }

    @Test func aStoreThatOnlySaysItRemovedTheBackupIsNotBelieved() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        await #expect(throws: HistoryBackupError.cannotRemoveOldFiles) {
            _ = try await old.backup(to: KeepingStore(inner: old.store)).turnOff()
        }
        #expect(try tableCount(old.database) == 3)
    }

    @Test func theWrongKeysCannotTurnItOff() async throws {
        let old = try OldMac()
        let other = try OldMac(moments: 1)
        _ = try await old.backup().run(now: day)
        let files = try await old.files()
        let wrong = HistoryBackup(
            database: old.database,
            dataDirectory: old.folder,
            keys: try RecoveryKeys(from: other.keys),
            lockedKeys: other.locked,
            store: old.store
        )
        await #expect(throws: HistoryBackupError.keysDoNotMatch) { _ = try await wrong.turnOff() }
        #expect(try await old.files() == files)
        #expect(try tableCount(old.database) == 3)
    }

    @Test func aLostMediaKeyDoesNotLeaveTheBackupBehind() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let right = try RecoveryKeys(from: old.keys)
        let backup = HistoryBackup(
            database: old.database,
            dataDirectory: old.folder,
            keys: try RecoveryKeys(database: right.database, media: Data(repeating: 1, count: 32)),
            lockedKeys: old.locked,
            store: old.store
        )
        #expect(try await backup.turnOff() == 0)
        #expect(try await old.files().isEmpty)
        #expect(try tableCount(old.database) == 0)
    }

    @Test func aMovedHistoryAlsoRemovesItsUnfinishedUpload() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let first = try await old.files().count { $0.contains("/history/") }
        await #expect(throws: BackupStop.self) {
            _ = try await old.backup(to: NoManifestStore(inner: old.store))
                .run(now: day.addingTimeInterval(60))
        }
        #expect(try await old.files().count { $0.contains("/history/") } > first)
        let (moved, folder) = try copied(old)
        #expect(try await old.backup(from: moved, in: folder).turnOff() == 0)
        #expect(try await old.files().isEmpty)
        #expect(try tableCount(moved) == 0)
    }

    @Test func aMovedRestoredMacAlsoRemovesItsUnfinishedUpload() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let names = try await old.files()
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        await #expect(throws: BackupStop.self) {
            _ = try await old.backup(
                from: database,
                in: new.folder,
                to: NoManifestStore(inner: old.store)
            ).run(now: day.addingTimeInterval(60))
        }
        #expect(try await old.files() != names)
        let folder = old.root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.copyItem(at: new.folder, to: folder)
        let moved = try RecallDatabase.open(in: folder, keyStore: old.keys)
        #expect(try await old.backup(from: moved, in: folder).turnOff() == 1)
        #expect(try await old.files() == names)
    }

    @Test(arguments: [false, true])
    func aBackupTheOtherMacMayHaveFinishedIsReported(isMoved: Bool) async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        try old.database.database.execute("UPDATE backup_started SET deletions = -1")
        guard isMoved else {
            #expect(try await old.backup().turnOff() == 0)
            #expect(try await old.files().isEmpty)
            return
        }
        let (moved, folder) = try copied(old)
        let backup = try old.backup(from: moved, in: folder)
        #expect(try await backup.turnOff() == 1)
        #expect(try tableCount(moved) == 0)
        #expect(try await backup.turnOff() == 1)
        _ = try await old.newMac().restore(from: old.store).run(code: old.code)
    }

    @Test func sendingDeletionsNeverPutsTheTablesBack() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let database = old.database
        let store = InterruptedStore(inner: old.store) {
            try database.removeBackupTables()
        }
        await #expect(throws: HistoryBackupError.deletedMeanwhile) {
            try await old.backup(to: store).sendDeletions()
        }
        #expect(try tableCount(old.database) == 0)
    }

    @Test func aDeletionDuringTheFirstListAddsNoTables() async throws {
        let old = try OldMac()
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        let store = InterruptedStore(inner: old.store) {
            let deleted = try other.deleteRecords(from: day, to: day.addingTimeInterval(5))
            #expect(deleted.backups.count == 1)
        }
        await #expect(throws: HistoryBackupError.deletedMeanwhile) {
            _ = try await old.backup(to: store).run(now: day)
        }
        #expect(try tableCount(old.database) == 0)
        #expect(DatabaseUpgrade.backups(in: old.folder).isEmpty)
        #expect(try await old.files().isEmpty)
        _ = try await old.backup().run(now: day)
        #expect(DatabaseUpgrade.backups(in: old.folder).count == 1)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        try expectSame(try new.open(), as: old.database)
    }

    @Test func aDeletionAfterTheCopyIsCheckedAddsNoTables() async throws {
        let old = try OldMac()
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        var backup = try old.backup()
        backup.reached = { step in
            guard step == .copyChecked else { return }
            _ = try other.deleteRecords(from: day, to: day.addingTimeInterval(5))
        }
        await #expect(throws: HistoryBackupError.deletedMeanwhile) {
            _ = try await backup.run(now: day)
        }
        #expect(try tableCount(old.database) == 0)
        #expect(DatabaseUpgrade.backups(in: old.folder).isEmpty)
    }

    @Test(arguments: [false, true])
    func turningOffWaitsForADeletionThatIsStillRunning(undone: Bool) async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        let watching = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        let isDeleting = AsyncStream.makeStream(of: Void.self)
        let mayFinish = DispatchSemaphore(value: 0)
        let end = day.addingTimeInterval(5)
        old.database.database.setBusyTimeout(milliseconds: 300_000)
        let deletion = Task {
            try await onOwnThread {
                try other.inTransaction {
                    try other.recordingForBackup(from: day, to: end, unless: false) {
                        let moments = try other.moments.delete(from: day, to: end)
                        isDeleting.continuation.finish()
                        mayFinish.wait()
                        if undone { throw BackupStop.now }
                        return DeletedRecords(moments: moments)
                    }
                }
            }
        }
        for await _ in isDeleting.stream {}
        let backup = try old.backup()
        let off = Task.detached { try await backup.turnOff() }
        defer { mayFinish.signal() }
        for _ in 0..<60_000 {
            if try await old.files().isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try await old.files().isEmpty)
        try await Task.sleep(for: .seconds(1))
        #expect(try tableCount(watching) == 3)
        mayFinish.signal()

        if undone {
            await #expect(throws: BackupStop.self) { try await deletion.value }
        } else {
            #expect(try await deletion.value.moments == 5)
        }
        #expect(try await off.value == 0)
        #expect(try tableCount(old.database) == 0)
        #expect(try old.database.moments.count() == (undone ? 40 : 35))
        let again = try other.deleteRecords(from: day.addingTimeInterval(10), to: .distantFuture)
        #expect(again.moments > 0 && !again.backupRemovalPending)
        #expect(try tableCount(other) == 0)
    }

    private func copied(_ old: OldMac) throws -> (RecallDatabase, URL) {
        let folder = old.root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.copyItem(at: old.folder, to: folder)
        return (try RecallDatabase.open(in: folder, keyStore: old.keys), folder)
    }

    @Test func aRestoredMacLeavesTheBackupItCameFrom() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        let files = try await old.files()
        #expect(try await old.backup(from: database, in: new.folder).turnOff() == 1)
        #expect(try await old.files() == files)
        #expect(try tableCount(database) == 0)
    }

    @Test(arguments: [false, true], [false, true])
    func whatARestoredMacDeletedStaysGoneAfterItTurnsOff(ownBackup: Bool, isSent: Bool)
        async throws
    {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        let backup = try old.backup(from: database, in: new.folder)
        if ownBackup { _ = try await backup.run(now: day.addingTimeInterval(60)) }
        let deleted = try database.deleteRecords(
            from: day.addingTimeInterval(3),
            to: day.addingTimeInterval(6)
        )
        #expect(deleted.moments > 0)
        if isSent { try await backup.sendDeletions() }

        #expect(try await backup.turnOff() == 1)
        #expect(try tableCount(database) == 0)
        let third = old.newMac("third")
        _ = try await third.restore(from: old.store).run(code: old.code)
        try expectSame(try third.open(), as: database)
    }

    @Test func whatWasDeletedBeforeAMoveStaysGoneAfterTurningOff() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        _ = try database.deleteRecords(
            from: day.addingTimeInterval(3),
            to: day.addingTimeInterval(6)
        )
        let folder = old.root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.copyItem(at: new.folder, to: folder)
        let moved = try RecallDatabase.open(in: folder, keyStore: old.keys)

        #expect(try await old.backup(from: moved, in: folder).turnOff() == 1)
        #expect(try tableCount(moved) == 0)
        let third = old.newMac("third")
        _ = try await third.restore(from: old.store).run(code: old.code)
        try expectSame(try third.open(), as: moved)
    }

    @Test func whatIsDeletedWhileTurningOffReachesTheOldBackup() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        _ = try await old.backup(from: database, in: new.folder)
            .run(now: day.addingTimeInterval(60))
        let deletion = OSAllocatedUnfairLock(initialState: false)
        let store = DeletingStore(inner: old.store) {
            let isFirst = deletion.withLock { done in
                defer { done = true }
                return !done
            }
            guard isFirst else { return }
            _ = try database.deleteRecords(
                from: day.addingTimeInterval(3),
                to: day.addingTimeInterval(6)
            )
        }

        #expect(try await old.backup(from: database, in: new.folder, to: store).turnOff() == 1)
        #expect(deletion.withLock { $0 })
        #expect(try tableCount(database) == 0)
        let third = old.newMac("third")
        _ = try await third.restore(from: old.store).run(code: old.code)
        try expectSame(try third.open(), as: database)
    }

    @Test func aThirdMacKeepsWhatTheSecondDeletedAndCountsTheFirstBackup() async throws {
        let first = try OldMac()
        _ = try await first.backup().run(now: day)
        let source = try first.database.backupLine().id
        let second = first.newMac("second")
        _ = try await second.restore(from: first.store).run(code: first.code)
        let onSecond = try second.open()
        let secondBackup = try first.backup(from: onSecond, in: second.folder)
        _ = try await secondBackup.run(now: day.addingTimeInterval(60))
        _ = try onSecond.deleteRecords(
            from: day.addingTimeInterval(3),
            to: day.addingTimeInterval(6)
        )
        try await secondBackup.sendDeletions()

        let third = first.newMac("third")
        _ = try await third.restore(from: first.store)
            .run(code: first.code, choosing: try onSecond.backupLine().id)
        let onThird = try third.open()
        let found = OSAllocatedUnfairLock(initialState: [UUID]())
        var thirdBackup = try first.backup(from: onThird, in: third.folder)
        thirdBackup.foundOlder = { ids in found.withLock { $0 = ids } }
        _ = try await thirdBackup.run(now: day.addingTimeInterval(120))
        #expect(found.withLock { $0 } == (try first.database.finishedBackups()))
        try await thirdBackup.removeRestoredBackup()

        let fourth = first.newMac("fourth")
        _ = try await fourth.restore(from: first.store).run(code: first.code, choosing: source)
        try expectSame(try fourth.open(), as: onSecond)
    }

    @Test func aRestoredMacLeavesNothingWhenTheOldBackupIsGone() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        let backup = try old.backup(from: database, in: new.folder)
        _ = try await backup.run(now: day.addingTimeInterval(60))
        _ = try database.deleteRecords(
            from: day.addingTimeInterval(3),
            to: day.addingTimeInterval(6)
        )
        #expect(try await old.backup().turnOff() == 1)
        #expect(try await backup.turnOff() == 0)
        #expect(try await old.files().isEmpty)
    }

    @Test func anotherMacsNewerBackupStaysAndIsReported() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        _ = try await old.backup(from: database, in: new.folder).run(
            now: day.addingTimeInterval(60)
        )
        try old.addMoment(90)
        _ = try await old.backup().run(now: day.addingTimeInterval(120))

        #expect(try await old.backup(from: database, in: new.folder).turnOff() == 1)

        #expect(try tableCount(database) == 0)
        let third = old.newMac("third")
        _ = try await third.restore(from: old.store).run(code: old.code)
        try expectSame(try third.open(), as: old.database)
    }

    @Test func aBackupThisDatabaseNeverKnewAboutStaysAndIsReported() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        try old.forgetEveryBackup()
        #expect(try await old.backup().turnOff() == 1)
        #expect(try tableCount(old.database) == 0)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        try expectSame(try new.open(), as: old.database)
    }
}

private struct DeletingStore: BackupStore {
    let inner: FolderBackupStore
    let onDelete: @Sendable () throws -> Void

    func list() async throws -> [BackupFile] { try await inner.list() }
    func put(_ file: URL, as name: String) async throws { try await inner.put(file, as: name) }
    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }
    func delete(_ name: String) async throws {
        try onDelete()
        try await inner.delete(name)
    }
}

private struct KeepingStore: BackupStore {
    let inner: FolderBackupStore

    func list() async throws -> [BackupFile] { try await inner.list() }

    func put(_ file: URL, as name: String) async throws { try await inner.put(file, as: name) }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws {}
}

private struct NoManifestStore: BackupStore {
    let inner: FolderBackupStore

    func list() async throws -> [BackupFile] { try await inner.list() }

    func put(_ file: URL, as name: String) async throws {
        guard !name.hasSuffix("/manifest") else { throw BackupStop.now }
        try await inner.put(file, as: name)
    }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws { try await inner.delete(name) }
}

private actor InterruptedStore: BackupStore {
    let inner: FolderBackupStore
    private var interruption: (@Sendable () throws -> Void)?

    init(inner: FolderBackupStore, _ interruption: @escaping @Sendable () throws -> Void) {
        self.inner = inner
        self.interruption = interruption
    }

    func list() async throws -> [BackupFile] {
        try interruption?()
        interruption = nil
        return try await inner.list()
    }

    func put(_ file: URL, as name: String) async throws { try await inner.put(file, as: name) }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws { try await inner.delete(name) }
}

private actor UnpluggedStore: BackupStore {
    let inner: FolderBackupStore
    let away: URL
    private var deletesLeft: Int

    init(inner: FolderBackupStore, away: URL, afterDeletes: Int) {
        self.inner = inner
        self.away = away
        deletesLeft = afterDeletes
    }

    private func unplugIfDue() throws {
        guard deletesLeft == 0 else { return }
        deletesLeft = -1
        try FileManager.default.moveItem(at: inner.folder, to: away)
    }

    func list() async throws -> [BackupFile] {
        let files = try await inner.list()
        try unplugIfDue()
        return files
    }

    func requireReachable() async throws { try await inner.requireReachable() }

    func put(_ file: URL, as name: String) async throws { try await inner.put(file, as: name) }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws {
        try await inner.delete(name)
        deletesLeft -= 1
        try unplugIfDue()
    }
}

private struct NoPartsStore: BackupStore {
    let inner: FolderBackupStore

    func list() async throws -> [BackupFile] { try await inner.list() }

    func put(_ file: URL, as name: String) async throws {
        guard !name.contains("/part-") else { throw BackupStop.now }
        try await inner.put(file, as: name)
    }

    func get(_ name: String, to destination: URL) async throws {
        try await inner.get(name, to: destination)
    }

    func delete(_ name: String) async throws { try await inner.delete(name) }
}
