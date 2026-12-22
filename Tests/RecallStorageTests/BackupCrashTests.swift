import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let tables = ["backup_line", "backup_started", "backup_deletions"]

private final class CrashingMac {
    enum Ending: Equatable {
        case finished
        case killed
        case failed(String)
    }

    let old: OldMac
    let folder: URL
    let store: FolderBackupStore
    private let keysFolder: URL
    private let lockedKeys: URL
    private let go: URL

    init(_ old: OldMac) throws {
        self.old = old
        let root = old.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        folder = root.appendingPathComponent("data", isDirectory: true)
        keysFolder = root.appendingPathComponent("keys", isDirectory: true)
        lockedKeys = root.appendingPathComponent("locked")
        go = root.appendingPathComponent("go")
        store = FolderBackupStore(folder: root.appendingPathComponent("disk", isDirectory: true))
        let files = FileManager.default
        try files.createDirectory(at: keysFolder, withIntermediateDirectories: true)
        try files.copyItem(at: old.folder, to: folder)
        for name in [KeyName.database, .media] {
            let key = try #require(try old.keys.readKey(named: name))
            try key.write(to: keysFolder.appendingPathComponent(name.rawValue))
        }
        try old.locked.write(to: lockedKeys)
        try Data().write(to: go)
    }

    func run(_ command: String, dyingAt variable: String? = nil, _ value: String = "")
        async throws -> Ending
    {
        let process = Process()
        let output = Pipe()
        process.executableURL = try #require(ProcessRace.helperURL)
        process.arguments = [command, folder.path, keysFolder.path, go.path]
        var environment = ProcessInfo.processInfo.environment
        environment["RECALL_TEST_STORE"] = store.folder.path
        environment["RECALL_TEST_LOCKED_KEYS"] = lockedKeys.path
        if let variable { environment[variable] = value }
        process.environment = environment
        process.standardOutput = output
        process.standardError = output
        try await withCheckedThrowingContinuation {
            (ended: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in ended.resume() }
            do { try process.run() } catch { return ended.resume(throwing: error) }
            let helper = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 90) { [weak process] in
                if process?.isRunning == true { kill(helper, SIGTERM) }
            }
        }
        if process.terminationReason == .uncaughtSignal, process.terminationStatus == SIGKILL {
            return .killed
        }
        guard process.terminationStatus == 0 else {
            let text = output.fileHandleForReading.readDataToEndOfFile()
            return .failed(String(decoding: text, as: UTF8.self))
        }
        return .finished
    }

    func open() throws -> RecallDatabase {
        try #require(try RecallDatabase.openExisting(in: folder, keyStore: old.keys))
    }

    func backup(of database: RecallDatabase) throws -> HistoryBackup {
        try old.backup(from: database, in: folder, to: store)
    }

    func restored() async throws -> RecallDatabase {
        let new = old.newMac(UUID().uuidString)
        _ = try await new.restore(from: store).run(code: old.code)
        return try new.open()
    }

    func safetyCopies() throws -> [RecallDatabase] {
        try DatabaseUpgrade.backups(in: folder).map { copy in
            let back = old.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: folder.appendingPathComponent(copy.name),
                to: back.appendingPathComponent(RecallDatabase.fileName)
            )
            return try RecallDatabase.open(in: back, keyStore: old.keys)
        }
    }

    func leftNothingBehind() throws -> Bool {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        return !names.contains("backup-staging")
            && !names.contains {
                $0.contains("-backup-") && ($0.hasSuffix("-wal") || $0.hasSuffix("-journal"))
            }
    }
}

private func hasTables(_ database: RecallDatabase) throws -> Set<String> {
    Set(try tables.filter { try Schema.hasTable($0, in: database.database) })
}

@Suite struct BackupCrashTests {
    private static let beforeTheCopyIsNamed: Set<HistoryBackup.Step> = [
        .databaseCloned, .journalCloned, .copySettled,
    ]

    @Test(arguments: HistoryBackup.Step.allCases.filter { $0 != .tablesDropped })
    func aCrashBeforeTheTablesAreSavedAddsNone(step: HistoryBackup.Step) async throws {
        let old = try OldMac()
        let mac = try CrashingMac(old)

        #expect(
            try await mac.run("back-up", dyingAt: "RECALL_TEST_DIE_AT_STEP", step.rawValue)
                == .killed
        )

        if step == .journalCloned {
            let journal = mac.folder.appendingPathComponent("backup-staging/safety-copy-wal")
            #expect(try Data(contentsOf: journal).isEmpty == false)
        }
        let database = try mac.open()
        try expectSame(database, as: old.database)
        #expect(try hasTables(database) == (step == .tablesSaved ? Set(tables) : []))
        let copies = try mac.safetyCopies()
        #expect(copies.count == (Self.beforeTheCopyIsNamed.contains(step) ? 0 : 1))
        for copy in copies {
            try expectSame(copy, as: old.database)
            #expect(try hasTables(copy).isEmpty)
        }
        #expect(try await mac.store.list().isEmpty)

        _ = try await mac.backup(of: database).run(now: backupDay)
        #expect(try hasTables(database) == Set(tables))
        #expect(try !mac.safetyCopies().isEmpty)
        #expect(try mac.leftNothingBehind())
        try expectSame(try await mac.restored(), as: old.database)
    }

    @Test func aCrashAtAnyPointOfAnUploadLosesNothing() async throws {
        let old = try OldMac()
        var crashes = 0
        while true {
            let mac = try CrashingMac(old)
            let ending = try await mac.run(
                "back-up",
                dyingAt: "RECALL_TEST_DIE_AT_CALL",
                String(crashes)
            )
            let database = try mac.open()
            try expectSame(database, as: old.database)
            #expect(try mac.safetyCopies().count == 1)
            guard ending == .killed else {
                #expect(ending == .finished)
                break
            }
            _ = try await mac.backup(of: database).run(now: backupDay)
            #expect(try mac.leftNothingBehind())
            try expectSame(try await mac.restored(), as: old.database)
            crashes += 1
            try #require(crashes < 100)
        }
        #expect(crashes > 5)
    }

    @Test func aCrashWhileTurningOffCanBeFinishedLater() async throws {
        let old = try OldMac()
        var crashes = 0
        while true {
            let mac = try CrashingMac(old)
            #expect(try await mac.run("back-up") == .finished)
            let ending = try await mac.run(
                "turn-off",
                dyingAt: "RECALL_TEST_DIE_AT_CALL",
                String(crashes)
            )
            let database = try mac.open()
            try expectSame(database, as: old.database)
            guard ending == .killed else {
                #expect(ending == .finished)
                #expect(try hasTables(database).isEmpty)
                #expect(try await mac.store.list().isEmpty)
                break
            }
            #expect(try hasTables(database) == Set(tables))
            try await finishTurningOff(mac, database)
            #expect(try hasTables(database).isEmpty)
            #expect(try await mac.store.list().isEmpty)
            #expect(try mac.leftNothingBehind())
            crashes += 1
            try #require(crashes < 100)
        }
        #expect(crashes > 5)
    }

    private func finishTurningOff(_ mac: CrashingMac, _ database: RecallDatabase) async throws {
        let hasHistory = try await mac.store.list().contains { $0.name.contains("/history/") }
        if !hasHistory {
            await #expect(throws: HistoryBackupError.backupNotFound) {
                _ = try await mac.backup(of: database).turnOff()
            }
        }
        #expect(
            try await mac.backup(of: database).turnOff(evenIfNotFound: !hasHistory) == 0
        )
    }

    @Test func aCrashWhileTheTablesAreRemovedKeepsThemAll() async throws {
        let old = try OldMac()
        let mac = try CrashingMac(old)
        #expect(try await mac.run("back-up") == .finished)
        let step = HistoryBackup.Step.tablesDropped.rawValue
        #expect(
            try await mac.run("turn-off", dyingAt: "RECALL_TEST_DIE_AT_STEP", step) == .killed
        )
        let database = try mac.open()
        try expectSame(database, as: old.database)
        #expect(try hasTables(database) == Set(tables))
        #expect(try await mac.store.list().isEmpty)
        try await finishTurningOff(mac, database)
        #expect(try hasTables(database).isEmpty)
    }
}
