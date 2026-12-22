import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

@Suite struct StartupRecoveryTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-startup-recovery-\(UUID().uuidString)")
    private let keys = InMemoryKeyStore()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var later: Date { start.addingTimeInterval(StartupRecovery.interval) }

    private func addMoment() throws {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        try database.moments.insert(
            Moment(
                timestamp: start,
                appName: "Notes",
                bundleID: "notes",
                windowTitle: "Plan",
                url: nil,
                text: "kept through the failed start",
                source: .accessibility
            )
        )
    }

    private func addAudio(_ path: String) throws {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        _ = try database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: path,
                startedAt: start,
                endedAt: start.addingTimeInterval(30),
                bytes: 5
            )
        )
    }

    private var file: URL { folder.appendingPathComponent(RecallDatabase.fileName) }

    private func open(_ recovery: StartupRecovery, keys: (any KeyStore)? = nil) throws
        -> RecallDatabase
    {
        try CaptureContext.openDatabase(
            in: folder,
            keyStore: keys ?? self.keys,
            reopening: recovery
        )
    }

    @Test func aStartBlockedByAnotherProcessTriesAgainAndFindsTheHistory() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        let key = try #require(try keys.readKey(named: .database))
        var other: Database? = try Database(url: file, key: key, exclusive: true)
        try other?.execute("BEGIN EXCLUSIVE; DELETE FROM pins")

        var recovery = StartupRecovery(dataDirectory: folder)
        let failure = #expect(throws: StorageError.self) { try open(recovery) }
        recovery.failed(try #require(failure), at: start)
        #expect(!recovery.isDue(now: later.addingTimeInterval(-1)))
        #expect(recovery.isDue(now: later))

        try other?.execute("COMMIT")
        other = nil
        #expect(try open(recovery).moments.count() == 1)
    }

    @Test func aStartThatCannotOpenItsJournalTriesAgain() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        let journal = folder.appendingPathComponent(RecallDatabase.fileName + "-wal")
        try? FileManager.default.removeItem(at: journal)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)

        var recovery = StartupRecovery(dataDirectory: folder)
        let failure = #expect(throws: StorageError.self) { try open(recovery) }
        recovery.failed(try #require(failure), at: start)
        #expect(recovery.isDue(now: later))

        try FileManager.default.removeItem(at: journal)
        #expect(try open(recovery).moments.count() == 1)
    }

    @Test(arguments: [
        StorageError.sqlite(code: 5, message: "locked"),
        .sqlite(code: 10, message: "disk I/O error"),
        .sqlite(code: 4_874, message: "disk I/O error"),
        .sqlite(code: 13, message: "full"),
        .sqlite(code: 14, message: "unable to open"),
        .keyLockFailed(path: "lock", errno: ENOSPC),
        .databaseInUseDuringUpgrade(path: "recall.db"),
    ])
    func aFailureThatCanClearIsTriedAgain(_ error: StorageError) throws {
        #expect(StartupRecovery.canClear(error))
    }

    @Test func aFullDiskReportedByTheFileSystemIsTriedAgain() {
        #expect(StartupRecovery.canClear(CocoaError(.fileWriteOutOfSpace)))
        #expect(StartupRecovery.canClear(POSIXError(.ENOSPC)))
    }

    @Test(arguments: [
        StorageError.wrongKey,
        .unknownSchemaVersion(99),
        .keyMissingForExistingDatabase(path: "recall.db"),
        .sqlite(code: 11, message: "malformed"),
        .upgradeBackupFailed(path: "recall.db", reason: "full"),
        .historyMissing(path: "recall.db"),
        .keychain(status: -128),
        .keychain(status: -25_293),
        .keychain(status: -25_308),
    ])
    func aFailureThatNeedsThePersonWaitsForRetry(_ error: StorageError) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        var recovery = StartupRecovery(dataDirectory: folder)
        recovery.failed(error, at: start)
        #expect(!recovery.isDue(now: .distantFuture))
    }

    @Test func aMissingOrReplacedDatabaseIsNeverOpenedByItself() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        var recovery = StartupRecovery(dataDirectory: folder)
        recovery.failed(StorageError.sqlite(code: 5, message: "locked"), at: start)

        try FileManager.default.removeItem(at: folder)
        #expect(!recovery.isDue(now: later))
        #expect(throws: StartupRecovery.DatabaseChanged.self) { try open(recovery) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        try addMoment()
        #expect(!recovery.isDue(now: later))
    }

    @Test func aDatabaseThatWasNeverThereIsNotCreatedByItself() {
        var recovery = StartupRecovery(dataDirectory: folder)
        recovery.failed(POSIXError(.ENOSPC), at: start)
        #expect(!recovery.isDue(now: later))
    }

    @Test(arguments: [false, true])
    func aFailedUpgradeThatLeftACopyIsNotRepeated(_ laterTry: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        var recovery = StartupRecovery(dataDirectory: folder)
        if laterTry {
            recovery.failed(StorageError.sqlite(code: 5, message: "locked"), at: start)
            recovery.willTry()
        }
        try DatabaseUpgrade().makeBackup(of: file)
        recovery.failed(StorageError.sqlite(code: 13, message: "full"), at: start)
        #expect(!recovery.isDue(now: later))
    }

    @Test func aCopyFromAnotherProcessDoesNotStopTheTries() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        var recovery = StartupRecovery(dataDirectory: folder)
        recovery.failed(StorageError.databaseInUseDuringUpgrade(path: file.path), at: start)
        try DatabaseUpgrade().makeBackup(of: file)
        #expect(recovery.isDue(now: later))

        recovery.willTry()
        recovery.failed(StorageError.sqlite(code: 5, message: "locked"), at: later)
        #expect(recovery.isDue(now: later.addingTimeInterval(StartupRecovery.interval)))
    }

    @Test func anEmptyFileIsNotTakenForTheHistory() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: file)
        var recovery = StartupRecovery(dataDirectory: folder)
        recovery.failed(StorageError.sqlite(code: 13, message: "full"), at: start)
        #expect(!recovery.isDue(now: later))
    }

    @Test(arguments: [false, true])
    func aDatabaseEmptiedInPlaceIsNotStartedOver(_ afterTheCheck: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        var recovery = StartupRecovery(dataDirectory: folder)
        recovery.failed(StorageError.sqlite(code: 5, message: "locked"), at: start)
        #expect(recovery.isDue(now: later))
        if !afterTheCheck { try #require(truncate(file.path, 0) == 0) }

        let emptying = MovingKeyStore(keys) { [file] in
            try #require(truncate(file.path, 0) == 0)
        }
        let failure = #expect(throws: (any Error).self) { try open(recovery, keys: emptying) }
        if afterTheCheck {
            #expect(failure as? StorageError == .historyMissing(path: file.path))
        } else {
            #expect(failure is StartupRecovery.DatabaseChanged)
        }
        #expect(!recovery.isDue(now: later))
        #expect(try Data(contentsOf: file).isEmpty)
    }

    @Test(
        arguments: [
            "media/audio/2026-12-21/kept.m4a.enc", "coverage/media/local/2026-12-21/kept.mp4.enc",
        ],
        [false, true]
    )
    func aDatabaseRebuiltByAnotherProcessDoesNotCostTheMedia(_ path: String, _ rebuilt: Bool)
        throws
    {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        let media = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: media.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("sound".utf8).write(to: media)
        try addAudio("media/audio/2026-12-21/kept.m4a.enc")
        var recovery = StartupRecovery(dataDirectory: folder)
        recovery.failed(StorageError.sqlite(code: 5, message: "locked"), at: start)
        guard rebuilt else {
            #expect(try open(recovery).moments.count() == 1)
            return
        }

        try #require(truncate(file.path, 0) == 0)
        _ = try #require(try RecallDatabase.openExisting(in: folder, keyStore: keys))

        let failure = #expect(throws: StorageError.self) { try open(recovery) }
        #expect(failure == .historyMissing(path: file.path))
        recovery.failed(try #require(failure), at: later)
        #expect(!recovery.isDue(now: .distantFuture))
        #expect(FileManager.default.fileExists(atPath: media.path))
    }

    @Test func aFolderThatCannotBeListedIsNotTriedAgain() throws {
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: folder.path
            )
            try? FileManager.default.removeItem(at: folder)
        }
        try addMoment()
        var recovery = StartupRecovery(dataDirectory: folder)
        recovery.failed(StorageError.sqlite(code: 5, message: "locked"), at: start)
        #expect(recovery.isDue(now: later))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o300],
            ofItemAtPath: folder.path
        )
        #expect(!recovery.isDue(now: later))
    }

    @Test(arguments: [false, true])
    func aDatabaseThatMovesAfterTheCheckIsNotReplaced(_ replaced: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        let recovery = StartupRecovery(dataDirectory: folder)
        let kept = folder.appendingPathComponent("kept.db")
        let moving = MovingKeyStore(keys) { [file] in
            try FileManager.default.moveItem(at: file, to: kept)
            if replaced { try FileManager.default.copyItem(at: kept, to: file) }
        }

        let failure = #expect(throws: (any Error).self) { try open(recovery, keys: moving) }
        #expect(failure is StartupRecovery.DatabaseChanged == replaced)
        #expect(FileManager.default.fileExists(atPath: file.path) == replaced)
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func aDatabaseThatMovesWhileAnotherStartFinishesIsNotReplaced() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        let recovery = StartupRecovery(dataDirectory: folder)
        let kept = folder.appendingPathComponent("kept.db")
        let locked = DispatchSemaphore(value: 0)
        let asked = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { [file, folder] in
            try? ProcessLock.schema.held(in: folder) {
                locked.signal()
                asked.wait()
                try FileManager.default.moveItem(at: file, to: kept)
            }
            locked.signal()
            released.signal()
        }
        locked.wait()

        let waiting = MovingKeyStore(keys) { asked.signal() }
        let failure = #expect(throws: (any Error).self) { try open(recovery, keys: waiting) }
        asked.signal()
        released.wait()
        #expect(failure is StorageError)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func anAutomaticTryNeverAsksTheKeychainForAPrompt() async throws {
        let asked = try await StartupRetry(delays: []).run(interactive: false) { $0 }
        #expect(!asked)
    }
}

private final class MovingKeyStore: KeyStore {
    private let keys: any KeyStore
    private var move: (() throws -> Void)?

    init(_ keys: any KeyStore, move: @escaping () throws -> Void) {
        self.keys = keys
        self.move = move
    }

    func readKey(named name: KeyName) throws -> Data? {
        let step = move
        move = nil
        try step?()
        return try keys.readKey(named: name)
    }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        try keys.addKey(key, named: name)
    }
}
