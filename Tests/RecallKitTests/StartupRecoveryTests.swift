import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

@Suite struct StartupRecoveryTests: @unchecked Sendable {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-startup-recovery-\(UUID().uuidString)")
    private let keys = InMemoryKeyStore()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var later: Date { start.addingTimeInterval(StartupRecovery.interval) }

    private func addMoment(at time: Date? = nil) throws {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        try database.moments.insert(
            Moment(
                timestamp: time ?? start,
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

    @Test func aStartBlockedByAnotherProcessTriesAgainAndFindsTheHistory() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        let key = try #require(try keys.readKey(named: .database))
        var other: Database? = try Database(url: file, key: key, exclusive: true)
        try other?.execute("BEGIN EXCLUSIVE; DELETE FROM pins")

        var recovery = StartupRecovery(dataDirectory: folder)
        let failure = try await onItsOwnThread { [self, recovery] in
            errorThrown { try open(recovery) }
        }
        recovery.failed(try #require(failure as? StorageError), at: start)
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

    private func addWaitingSound(withNote: Bool) throws -> URL {
        let files = try EncryptedFileStore.open(in: folder, keyStore: keys)
        let path = try files.write(
            Data("sound".utf8),
            kind: .audio,
            startedAt: start,
            fileExtension: "m4a"
        )
        if withNote {
            let clip = AudioSegment(
                stream: .mic,
                file: path,
                startedAt: start,
                endedAt: start.addingTimeInterval(30),
                bytes: try EncryptedFileStore.size(of: files.folder.url(for: path))
            )
            try PendingMediaRows.keep(.audio(clip), in: files)
        }
        return try files.folder.url(for: path)
    }

    @Test(arguments: [false, true])
    func aHistoryWithOnlyTextAndOneWaitingRecordingIsNotLost(_ withNote: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment(at: Date(timeIntervalSinceNow: -3_600))
        let sound = try addWaitingSound(withNote: withNote)
        var recovery = StartupRecovery(dataDirectory: folder)
        recovery.failed(StorageError.sqlite(code: 5, message: "locked"), at: start)
        #expect(recovery.isDue(now: later))

        let database = try open(recovery)
        #expect(try database.moments.count() == 1)
        let files = try EncryptedFileStore.open(in: folder, keyStore: keys)
        let report = try MediaSweep(
            database: database,
            mediaFolder: files.folder,
            playbackFolder: folder.appendingPathComponent("playback"),
            mediaFiles: LazyMediaFiles { files }
        ).run()
        #expect(report.errors == [] && report.lost == 0 && report.removed == 0)
        #expect(try database.mediaFilePaths().count == (withNote ? 1 : 0))
        #expect(FileManager.default.fileExists(atPath: sound.path))
    }

    @Test(arguments: [false, true])
    func aRebuiltDatabaseWithOnlyNewTextIsStillLost(_ withNote: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment(at: Date(timeIntervalSinceNow: -3_600))
        let sound = try addWaitingSound(withNote: withNote)
        let recovery = StartupRecovery(dataDirectory: folder)
        try #require(truncate(file.path, 0) == 0)
        _ = try #require(try RecallDatabase.openExisting(in: folder, keyStore: keys))
        try addMoment(at: Date(timeIntervalSinceNow: 60))

        #expect(throws: StorageError.historyMissing(path: file.path)) { try open(recovery) }
        #expect(FileManager.default.fileExists(atPath: sound.path))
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

    @Test func aDatabaseThatMovesWhileAnotherStartFinishesIsNotReplaced() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        let recovery = StartupRecovery(dataDirectory: folder)
        let kept = folder.appendingPathComponent("kept.db")
        let locked = DispatchSemaphore(value: 0)
        let asked = DispatchSemaphore(value: 0)
        let otherStart = startedOnItsOwnThread { [file, folder] in
            try ProcessLock.schema.held(in: folder) {
                locked.signal()
                try wait(for: asked, "this start to read its key")
                try FileManager.default.moveItem(at: file, to: kept)
            }
        }

        let failure = try await onItsOwnThread { [self] in
            try wait(for: locked, "the other start to take the lock")
            defer { asked.signal() }
            return errorThrown {
                try open(recovery, keys: MovingKeyStore(keys) { asked.signal() })
            }
        }
        for try await _ in otherStart {}
        #expect(failure is StorageError)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func anAutomaticTryGivesUpOnALongUpgradeAndComesBack() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        var recovery = StartupRecovery(dataDirectory: folder)
        let locked = DispatchSemaphore(value: 0)
        let gaveUp = DispatchSemaphore(value: 0)
        let otherStart = startedOnItsOwnThread { [file, folder] in
            try ProcessLock.schema.held(in: folder) {
                try DatabaseUpgrade().makeBackup(of: file)
                locked.signal()
                try wait(for: gaveUp, "the automatic try to give up")
            }
        }

        let failure = try await onItsOwnThread { [self, recovery] in
            defer { gaveUp.signal() }
            try wait(for: locked, "the other start to take the lock")
            return errorThrown { try open(recovery) }
        }
        for try await _ in otherStart {}
        let lock = folder.appendingPathComponent(ProcessLock.schema.fileName).path
        let seconds = RecallDatabase.automaticWait
        #expect(failure as? StorageError == .lockWaitTimedOut(path: lock, seconds: seconds))
        recovery.failed(try #require(failure), at: start)
        #expect(recovery.isDue(now: later))
        #expect(try open(recovery).moments.count() == 1)
    }

    enum Change { case emptied, moved, replaced }

    @Test(arguments: [
        (Change.emptied, RecallDatabase.OpenStep.measured), (.emptied, .opened),
        (.moved, .measured), (.moved, .opened), (.replaced, .opened),
    ])
    func anAutomaticTryStopsWhenTheFileChangesWhileItOpens(
        _ change: Change,
        _ step: RecallDatabase.OpenStep
    ) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try addMoment()
        var recovery = StartupRecovery(dataDirectory: folder)
        let kept = folder.appendingPathComponent("kept.db")
        var tries = 0

        let failure = errorThrown {
            try RecallDatabase.connect(
                databaseURL: file,
                keyStore: keys,
                creates: false,
                needsHistory: true,
                isAutomatic: true,
                during: { now in
                    guard now == step else { return }
                    tries += 1
                    if change == .emptied {
                        try #require(truncate(file.path, 0) == 0)
                    } else {
                        try FileManager.default.moveItem(at: file, to: kept)
                    }
                    if change == .replaced {
                        try FileManager.default.copyItem(at: kept, to: file)
                    }
                }
            )
        }
        #expect(tries == 1)
        recovery.failed(try #require(failure), at: start)
        #expect(!recovery.isDue(now: later))
        #expect(FileManager.default.fileExists(atPath: file.path) == (change != .moved))
        if change == .emptied { #expect(try Data(contentsOf: file).isEmpty) }
    }

    @Test func aFileThatVanishedIsNotTriedAgain() {
        #expect(!StartupRecovery.canClear(POSIXError(.ESTALE)))
    }

    @Test func anAutomaticTryNeverAsksTheKeychainForAPrompt() async throws {
        let asked = try await StartupRetry(delays: []).run(interactive: false) { $0 }
        #expect(!asked)
    }
}

private struct StillWaiting: Error, CustomStringConvertible {
    let description: String
}

private func wait(for signal: DispatchSemaphore, _ what: String) throws {
    guard signal.wait(timeout: .now() + 60) == .success else {
        throw StillWaiting(description: "Waited 60 seconds for \(what).")
    }
}

private func errorThrown(_ work: () throws -> some Any) -> (any Error)? {
    do {
        _ = try work()
        return nil
    } catch {
        return error
    }
}

private func startedOnItsOwnThread(
    _ work: @escaping @Sendable () throws -> Void
) -> AsyncThrowingStream<Void, any Error> {
    let (ends, end) = AsyncThrowingStream<Void, any Error>.makeStream()
    Thread.detachNewThread { end.finish(throwing: errorThrown(work)) }
    return ends
}

private func onItsOwnThread<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
        Thread.detachNewThread { continuation.resume(with: Swift.Result { try work() }) }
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
