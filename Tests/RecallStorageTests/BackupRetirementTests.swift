import Foundation
import Testing

@testable import RecallStorage

@Suite struct BackupRetirementTests {
    private let name = "recall.db-backup-20270113-080000"
    private let time = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func reopenFinishesOnlyTheCommittedCopiesAndKeepsLaterWrites() throws {
        let folder = try makeTemporaryFolder("retirement")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        let key = InMemoryKeyStore()
        let db = try RecallDatabase.open(in: folder, keyStore: key)
        let original = try db.pins.insert(Pin(time: time, app: "Test", title: "First"))
        let copies = ["", "-wal", "-shm"].map { folder.appendingPathComponent(name + $0) }
        for copy in copies { try Data([5]).write(to: copy) }
        try db.inTransaction {
            _ = try db.pins.delete(from: time - 1, to: time + 1)
            try BackupRetirement.enqueue(in: db.database, directory: folder)
        }
        #expect(try db.hasPendingBackupRemoval())
        #expect(try !db.pins.newest().contains(original))
        let later = try db.pins.insert(Pin(time: time, app: "Test", title: "Later"))
        try manager.removeItem(at: copies[0])
        let newer = folder.appendingPathComponent("recall.db-backup-20270114-080000")
        try Data([7]).write(to: newer)
        for _ in 0..<2 {
            let recovered = try RecallDatabase.open(in: folder, keyStore: key)
            #expect(try !recovered.hasPendingBackupRemoval())
            #expect(try recovered.pins.newest() == [later])
            #expect(try Data(contentsOf: newer) == Data([7]))
            for copy in copies { #expect(!manager.fileExists(atPath: copy.path)) }
        }
    }

    @Test func abortedTransactionLeavesTheCopyAndNoAuthority() throws {
        let folder = try makeTemporaryFolder("aborted")
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = InMemoryKeyStore()
        let db = try RecallDatabase.open(in: folder, keyStore: key)
        let copy = folder.appendingPathComponent(name)
        try Data([8]).write(to: copy)
        let pin = try db.pins.insert(Pin(time: time, app: "Test", title: "First"))
        enum Stop: Error { case aborted }
        #expect(throws: Stop.self) {
            try db.inTransaction {
                _ = try db.pins.delete(from: time - 1, to: time + 1)
                try BackupRetirement.enqueue(in: db.database, directory: folder)
                throw Stop.aborted
            }
        }
        let reopened = try RecallDatabase.open(in: folder, keyStore: key)
        #expect(try !reopened.hasPendingBackupRemoval())
        #expect(try reopened.pins.newest() == [pin])
        #expect(try Data(contentsOf: copy) == Data([8]))
    }

    @Test(arguments: ["new", "link", "hardlink", "changed"])
    func changedIdentityStaysOnHold(change: String) throws {
        let folder = try makeTemporaryFolder("changed")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        let key = InMemoryKeyStore()
        let db = try RecallDatabase.open(in: folder, keyStore: key)
        let copy = folder.appendingPathComponent(name + "-wal")
        let kept = folder.appendingPathComponent("other")
        try Data([1]).write(to: copy)
        try db.inTransaction {
            try BackupRetirement.enqueue(in: db.database, directory: folder)
        }
        switch change {
        case "new":
            try manager.moveItem(at: copy, to: kept)
            try Data([1]).write(to: copy)
        case "link":
            try manager.moveItem(at: copy, to: kept)
            try manager.createSymbolicLink(at: copy, withDestinationURL: kept)
        case "hardlink":
            try manager.linkItem(at: copy, to: kept)
        default:
            try Data([2, 3]).write(to: copy)
        }
        let reopened = try RecallDatabase.open(in: folder, keyStore: key)
        #expect(try reopened.hasPendingBackupRemoval())
        #expect(manager.fileExists(atPath: copy.path))
        let result = try BackupRetirement.finish(in: db.database, directory: folder)
        #expect(!result.errors.isEmpty)
        #expect(manager.fileExists(atPath: copy.path))
    }

    @Test func ordinaryDeleteRetiresAnOrphanOnReopenWhenWritableAgain() throws {
        let folder = try makeTemporaryFolder("retry")
        let manager = FileManager.default
        let copy = folder.appendingPathComponent(name + "-shm")
        defer {
            try? manager.setAttributes([.immutable: false], ofItemAtPath: copy.path)
            try? manager.removeItem(at: folder)
        }
        let key = InMemoryKeyStore()
        let db = try RecallDatabase.open(in: folder, keyStore: key)
        try Data([4]).write(to: copy)
        try manager.setAttributes([.immutable: true], ofItemAtPath: copy.path)
        let result = try db.deleteRecords(from: time - 1, to: time + 1)
        #expect(!result.backupErrors.isEmpty)
        #expect(try db.hasPendingBackupRemoval())
        try manager.setAttributes([.immutable: false], ofItemAtPath: copy.path)
        let reopened = try RecallDatabase.open(in: folder, keyStore: key)
        #expect(try !reopened.hasPendingBackupRemoval())
        #expect(!manager.fileExists(atPath: copy.path))
    }

    @Test func pendingCopyDoesNotPreventAnUnrelatedDeletion() throws {
        let folder = try makeTemporaryFolder("blocked-copy")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        let db = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let blocked = folder.appendingPathComponent(name)
        try Data([1]).write(to: blocked)
        try db.inTransaction {
            try BackupRetirement.enqueue(in: db.database, directory: folder)
        }
        try manager.moveItem(at: blocked, to: folder.appendingPathComponent("other"))
        try Data([2]).write(to: blocked)
        let second = folder.appendingPathComponent("recall.db-backup-20270114-080000")
        try Data([3]).write(to: second)
        try db.pins.insert(Pin(time: time, app: "Test", title: "Remove"))
        let result = try db.deleteRecords(from: time - 1, to: time + 1)
        #expect(result.pins == 1)
        #expect(try db.pins.newest().isEmpty)
        #expect(result.backups == [second.lastPathComponent])
        #expect(!result.backupErrors.isEmpty)
        #expect(try db.hasPendingBackupRemoval())
        #expect(try Data(contentsOf: blocked) == Data([2]))
        #expect(!manager.fileExists(atPath: second.path))
    }

    @Test func laterUpgradeRequiresResolvedRemoval() throws {
        let folder = try makeTemporaryFolder("incomplete-copy")
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = DatabaseKey.random()
        let url = folder.appendingPathComponent(RecallDatabase.fileName)
        let copy = folder.appendingPathComponent(name)
        try Data([9]).write(to: copy)
        do {
            let db = try Database(url: url, key: key)
            try Schema.migrate(db, steps: Array(Schema.migrations.prefix(8)))
            try db.inTransaction {
                try BackupRetirement.enqueue(in: db, directory: folder)
            }
        }
        #expect(throws: BackupRetirement.Failure.self) {
            _ = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore(key: key))
        }
        #expect(try Schema.version(of: Database(url: url, key: key)) == 8)
        #expect(try Data(contentsOf: copy) == Data([9]))
        #expect(DatabaseUpgrade.backups(in: folder).count == 1)
    }

    @Test func twoReadersCanFinishACommittedJobOnce() async throws {
        let folder = try makeTemporaryFolder("copy-race")
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = InMemoryKeyStore()
        let db = try RecallDatabase.open(in: folder, keyStore: key)
        let second = try RecallDatabase.open(in: folder, keyStore: key)
        try Data([5]).write(to: folder.appendingPathComponent(name))
        try db.inTransaction {
            try BackupRetirement.enqueue(in: db.database, directory: folder)
        }
        let reports = try await withThrowingTaskGroup(of: [String].self) { group in
            for reader in [db, second] {
                group.addTask {
                    let result = try BackupRetirement.finish(in: reader.database, directory: folder)
                    #expect(result.errors.isEmpty)
                    return result.removed
                }
            }
            var all: [String] = []
            for try await report in group { all += report }
            return all
        }
        #expect(reports == [name])
        #expect(try !db.hasPendingBackupRemoval())
    }

    @Test(arguments: ["", "-wal", "-shm"])
    func incompleteBackupGroupsDoNotCountAsDeleted(keptPart: String) throws {
        let folder = try makeTemporaryFolder("partial-copy")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        let key = InMemoryKeyStore()
        let db = try RecallDatabase.open(in: folder, keyStore: key)
        let retained = folder.appendingPathComponent(name + keptPart)
        let link = folder.appendingPathComponent("keep")
        let removed = folder.appendingPathComponent(name + (keptPart.isEmpty ? "-wal" : ""))
        let other = folder.appendingPathComponent("recall.db-backup-20270114-080000")
        try Data([1]).write(to: retained)
        try manager.linkItem(at: retained, to: link)
        try Data([2]).write(to: removed)
        try Data([3]).write(to: other)

        let report = try db.deleteRecords(from: time - 1, to: time + 1)
        #expect(report.backups == [other.lastPathComponent])
        #expect(!report.backupErrors.isEmpty)
        #expect(!manager.fileExists(atPath: removed.path))
        #expect(!manager.fileExists(atPath: other.path))
        let reopened = try RecallDatabase.open(in: folder, keyStore: key)
        #expect(try reopened.hasPendingBackupRemoval())
        #expect(try Data(contentsOf: retained) == Data([1]))
        #expect(try Data(contentsOf: link) == Data([1]))
    }

    @Test func anUnsafeEntryDoesNotProtectAnotherBackup() throws {
        let folder = try makeTemporaryFolder("mixed-retirement")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        let key = InMemoryKeyStore()
        let db = try RecallDatabase.open(in: folder, keyStore: key)
        let unsafe = folder.appendingPathComponent(name + "-wal")
        let target = folder.appendingPathComponent("keep")
        try Data([9]).write(to: target)
        try manager.createSymbolicLink(at: unsafe, withDestinationURL: target)
        let old = folder.appendingPathComponent("recall.db-backup-20270114-080000")
        try Data([7]).write(to: old)
        let report = try db.deleteRecords(from: time - 1, to: time + 1)
        #expect(!report.backupErrors.isEmpty)
        #expect(report.backups == [old.lastPathComponent])
        #expect(!manager.fileExists(atPath: old.path))
        let reopened = try RecallDatabase.open(in: folder, keyStore: key)
        #expect(try reopened.hasPendingBackupRemoval())
        #expect(try Data(contentsOf: unsafe) == Data([9]))
        #expect(try Data(contentsOf: target) == Data([9]))
    }
}
