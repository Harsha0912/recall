import Foundation
import Testing

@testable import RecallStorage

private let marker = "pomelofarthing"
private let upgradeTime = Date(timeIntervalSince1970: 1_800_000_000)

private struct OldFile {
    let folder: URL
    let key = DatabaseKey.random()

    init(moments: Int = 3) throws {
        folder = try makeTemporaryFolder("upgrade")
        let connection = try Database(url: url, key: key)
        try connection.execute("PRAGMA journal_mode = WAL")
        try Schema.migrate(connection, steps: Array(Schema.migrations.prefix(4)))
        for index in 0..<moments {
            try connection.execute(
                """
                INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, text, source)
                VALUES ('\(UUID().uuidString)', \(1_000 + index), 'Notes', 'com.apple.Notes',
                        'Old', 'version four note \(index) about \(marker)', 'accessibility');
                """
            )
        }
    }

    var url: URL { folder.appendingPathComponent(RecallDatabase.fileName) }

    func version() throws -> Int {
        try Schema.version(of: try Database(url: url, key: key))
    }

    func open(_ upgrade: DatabaseUpgrade) throws -> RecallDatabase {
        try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore(key: key), upgrade: upgrade)
    }

    func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }
}

private func fixedUpgrade(
    copy: @escaping DatabaseUpgrade.Copy = { try FileManager.default.copyItem(at: $0, to: $1) },
    freeBytes: @escaping @Sendable (URL) -> Int64? = { _ in nil },
    busy: Int32 = 5_000,
    progress: @escaping @Sendable (UpgradeProgress) -> Void = { _ in }
) -> DatabaseUpgrade {
    DatabaseUpgrade(
        now: { upgradeTime },
        copy: copy,
        freeBytes: freeBytes,
        busyMilliseconds: busy,
        progress: progress
    )
}

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [UpgradeProgress] = []

    func add(_ step: UpgradeProgress) {
        lock.withLock { steps.append(step) }
    }

    var all: [UpgradeProgress] { lock.withLock { steps } }
}

@Test func anOlderFileIsCopiedStillEncryptedBeforeItIsUpgraded() throws {
    let old = try OldFile()

    let upgraded = try old.open(fixedUpgrade())

    #expect(try upgraded.schemaVersion() == Schema.latestVersion)
    #expect(try waitsForTheDriveAtEachMerge(upgraded.database))
    let backupName = "recall.db-backup-20270115-080000"
    #expect(try old.files().contains(backupName))
    let backup = old.folder.appendingPathComponent(backupName)
    let bytes = try Data(contentsOf: backup)
    #expect(!bytes.starts(with: Data("SQLite format 3".utf8)))
    #expect(bytes.range(of: Data(marker.utf8)) == nil)
    let restored = try makeTemporaryFolder("restored")
    try FileManager.default.copyItem(
        at: backup,
        to: restored.appendingPathComponent(RecallDatabase.fileName)
    )
    let copy = try Database(
        url: restored.appendingPathComponent(RecallDatabase.fileName),
        key: old.key
    )
    #expect(try Schema.version(of: copy) == 4)
    let count = try copy.prepare("SELECT count(*) FROM moments")
    #expect(try count.step() && count.int(at: 0) == 3)
    #expect(try upgraded.moments.search(marker).count == 3)
}

@Test func aHistoryEmptiedJustBeforeItsUpgradeIsNotCopiedOrStartedOver() throws {
    let old = try OldFile()
    let file = old.folder.appendingPathComponent(RecallDatabase.fileName)
    for end in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + end) }
    try FileHandle(forWritingTo: file).truncate(atOffset: 0)

    #expect(throws: StorageError.historyMissing(path: file.path)) {
        try fixedUpgrade().run(databaseURL: file, key: old.key)
    }

    #expect(DatabaseUpgrade.backups(in: old.folder).isEmpty)
    let database = try Database(url: file, key: old.key)
    #expect(throws: StorageError.historyMissing(path: file.path)) {
        try RecallDatabase.requireHistory(in: database, at: file)
    }
}

@Test func aFailedCopyChangesNothingAndLeavesNoHalfBackup() throws {
    let old = try OldFile()
    let before = try old.files()

    #expect(throws: StorageError.self) {
        try old.open(
            fixedUpgrade(copy: { source, target in
                try Data("half".utf8).write(to: target)
                throw CocoaError(.fileWriteOutOfSpace)
            })
        )
    }

    #expect(try old.version() == 4)
    #expect(try old.files().filter { $0.contains("backup") }.isEmpty)
    #expect(
        try old.files().filter { !$0.hasSuffix(".lock") }
            == before.filter { !$0.hasSuffix(".lock") }
    )
}

@Test func aBackupMadeInTheSameSecondIsNeverDeletedByTheFailedCopy() throws {
    let old = try OldFile()
    let name = "recall.db-backup-20270115-080000"
    let existing = old.folder.appendingPathComponent(name)
    let sentinel = Data("earlier good backup".utf8)
    try sentinel.write(to: existing)

    #expect(throws: StorageError.self) {
        try fixedUpgrade().makeBackup(of: old.url)
    }

    #expect(try Data(contentsOf: existing) == sentinel)
}

@Test func tooLittleFreeSpaceStopsBeforeCopyingAndSaysHowMuchIsNeeded() throws {
    let old = try OldFile()

    var message = ""
    do {
        _ = try old.open(fixedUpgrade(freeBytes: { _ in 1_000 }))
    } catch let error as StorageError {
        message = error.description
    }

    #expect(message.contains("Nothing was changed"))
    #expect(message.contains("MB free"))
    #expect(try old.version() == 4)
    #expect(try old.files().filter { $0.contains("backup") }.isEmpty)
}

@Test func anOlderConnectionStillHoldingTheFileStopsTheUpgrade() throws {
    let old = try OldFile()
    let holder = try Database(url: old.url, key: old.key)
    try holder.execute("SELECT count(*) FROM moments")

    var failure: StorageError?
    do {
        _ = try old.open(fixedUpgrade(busy: 50))
    } catch let error as StorageError {
        failure = error
    }

    #expect(failure == .databaseInUseDuringUpgrade(path: old.url.path))
    #expect(failure?.description.contains("Quit Recall") == true)
    let count = try holder.prepare("SELECT count(*) FROM moments")
    #expect(try count.step() && count.int(at: 0) == 3)
    #expect(try Schema.version(of: holder) == 4)
    #expect(try old.files().filter { $0.contains("backup") }.isEmpty)
}

@Test func theUpgradeReportsProgressAndRemovesItsMarker() throws {
    let old = try OldFile(moments: 2_500)
    let steps = Steps()

    let upgraded = try old.open(fixedUpgrade(progress: { steps.add($0) }))

    let seen = steps.all
    #expect(seen.first == UpgradeProgress(toVersion: 6, done: 0, total: 2_500))
    #expect(seen.last == UpgradeProgress(toVersion: 6, done: 2_500, total: 2_500))
    #expect(seen.count == 4)
    #expect(seen.last?.line == "Upgrading the database: 2500 of 2500 moments (100%)")
    #expect(!(try old.files()).contains { $0.hasSuffix("-upgrading.json") })
    #expect(try upgraded.moments.search(marker, limit: 5_000).count == 2_500)
    #expect(DatabaseUpgrade.running(in: old.folder) == nil)
}

@Test func aRunningUpgradeIsReportedOnlyWhileItHoldsTheLock() throws {
    let folder = try makeTemporaryFolder("upgrade-marker")
    let step = UpgradeProgress(toVersion: 6, done: 40, total: 100)
    try JSONEncoder().encode(step).write(
        to: folder.appendingPathComponent("recall.db-upgrading.json")
    )

    let whileHeld = try ProcessLock.schema.held(in: folder) {
        DatabaseUpgrade.running(in: folder)
    }

    #expect(whileHeld == step)
    #expect(DatabaseUpgrade.running(in: folder) == nil)
}

@Test(arguments: ["-wal", "-shm"])
func aFailedBackupSidecarRemovalCanBeRetried(suffix: String) throws {
    let folder = try makeTemporaryFolder("backup-sidecar")
    defer { try? FileManager.default.removeItem(at: folder) }
    let name = "recall.db-backup-20270113-080000"
    let sidecar = folder.appendingPathComponent(name + suffix)
    let manager = FileManager.default
    for part in ["", "-wal", "-shm"] {
        try Data().write(to: folder.appendingPathComponent(name + part))
    }
    try manager.setAttributes([.immutable: true], ofItemAtPath: sidecar.path)
    defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: sidecar.path) }
    let first = DatabaseUpgrade.removeAllBackups(in: folder, includingOrphans: true)
    #expect(first.errors.count == 1)
    #expect(first.removed.isEmpty)
    #expect(manager.fileExists(atPath: sidecar.path))
    #expect(DatabaseUpgrade.removeAllBackups(in: folder, includingOrphans: true).errors.count == 1)
    try manager.setAttributes([.immutable: false], ofItemAtPath: sidecar.path)
    #expect(DatabaseUpgrade.backups(in: folder).isEmpty)
    #expect(DatabaseUpgrade.removeAllBackups(in: folder).removed.isEmpty)
    #expect(manager.fileExists(atPath: sidecar.path))
    let retry = DatabaseUpgrade.removeAllBackups(in: folder, includingOrphans: true)
    #expect(retry.errors.isEmpty)
    #expect(retry.removed == [name])
    #expect(try manager.contentsOfDirectory(atPath: folder.path).isEmpty)
}

@Test func backupCleanupLeavesUnrelatedFilesAndDirectoriesAlone() throws {
    let folder = try makeTemporaryFolder("backup-unrelated")
    defer { try? FileManager.default.removeItem(at: folder) }
    let name = "recall.db-backup-20270113-080000"
    let directory = folder.appendingPathComponent(name + "-wal")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let kept = [
        directory.appendingPathComponent("keep"), folder.appendingPathComponent(name + "-shm.tmp"),
    ]
    for file in kept { try Data().write(to: file) }
    let result = DatabaseUpgrade.removeAllBackups(in: folder, includingOrphans: true)
    #expect(result.removed.isEmpty)
    #expect(result.errors.count == 1)
    for file in kept { #expect(FileManager.default.fileExists(atPath: file.path)) }
}

@Test func backupsOlderThanAWeekAreListedForRemoval() throws {
    let folder = try makeTemporaryFolder("upgrade-backups")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    for days in [8.0, 2] {
        let name =
            "recall.db-backup-" + DatabaseUpgrade.stamp(now.addingTimeInterval(-days * 86_400))
        try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        try Data("x".utf8).write(to: folder.appendingPathComponent(name + "-wal"))
    }

    let expired = DatabaseUpgrade.expiredBackups(in: folder, now: now)

    #expect(expired == ["recall.db-backup-20270107-080000"])
    try DatabaseUpgrade.removeBackup(named: expired[0], in: folder)
    let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    #expect(left == ["recall.db-backup-20270113-080000", "recall.db-backup-20270113-080000-wal"])
}

extension ProcessRaceTests {
    @Test func anotherProcessUpgradingWhileAnOlderOneHoldsTheFileRefusesWithAClearMessage()
        async throws
    {
        let root = try makeTemporaryFolder("upgrade-held")
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try OldFile()
        let data = old.folder
        let keys = try makeKeysFolder(in: root)
        try old.key.write(to: keys.appendingPathComponent(KeyName.database.rawValue))
        let holder = try Database(url: old.url, key: old.key)
        try holder.execute("SELECT count(*) FROM moments")
        let race = ProcessRace(
            dataDirectory: data,
            keysFolder: keys,
            environment: ["RECALL_TEST_UPGRADE_BUSY_MS": "100"]
        )

        let outputs = try await race.run("open-database", copies: 1)

        #expect(outputs.count == 1)
        #expect(outputs.first?.contains("Quit Recall") == true)
        #expect(try Schema.version(of: holder) == 4)
    }
}

@Test func anUpgradeThatIsNotAllowedChangesNothing() throws {
    let old = try OldFile()
    let before = try old.version()
    var upgrade = fixedUpgrade()
    upgrade.isAllowed = false

    #expect(throws: StorageError.upgradeNotAllowedHere(path: old.url.path)) {
        try old.open(upgrade)
    }

    #expect(try old.version() == before)
    #expect(try !old.files().contains { $0.contains(DatabaseUpgrade.backupInfix) })
}
