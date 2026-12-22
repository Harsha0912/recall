import Foundation
import RecallCore
import Testing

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

    @Test func turningBackOnMakesANewSafetyCopyAndBackup() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        #expect(try await old.backup().turnOff() == 0)
        _ = try await old.backup().run(now: day.addingTimeInterval(60))
        #expect(
            DatabaseUpgrade.backups(in: old.folder).map(\.date)
                == [day, day.addingTimeInterval(60)]
        )
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        try expectSame(try new.open(), as: old.database)
    }

    @Test func turningOffWhatWasNeverOnTouchesNothing() async throws {
        let old = try OldMac()
        let before = try FileManager.default.contentsOfDirectory(atPath: old.folder.path)
        let store = FailingStore(inner: old.store, calls: Calls(0))
        #expect(try await old.backup(to: store).turnOff() == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: old.folder.path) == before)
        #expect(try tableCount(old.database) == 0)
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

    @Test func aRestoredMacRemovesTheBackupItCameFrom() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let database = try new.open()
        #expect(try await old.backup(from: database, in: new.folder).turnOff() == 0)
        #expect(try await old.files().isEmpty)
        #expect(try tableCount(database) == 0)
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
        try old.database.forgetBackups(except: [])
        #expect(try await old.backup().turnOff() == 1)
        #expect(try tableCount(old.database) == 0)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        try expectSame(try new.open(), as: old.database)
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
