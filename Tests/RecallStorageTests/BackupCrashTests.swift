import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let tables = ["backup_line", "backup_started", "backup_deletions"]

private enum Ending: Equatable {
    case finished
    case killed
    case failed(String)
}

private func runHelper(_ arguments: [String], _ added: [String: String]) async throws -> Ending {
    let process = Process()
    let output = Pipe()
    process.executableURL = try #require(ProcessRace.helperURL)
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(added) { $1 }
    process.standardOutput = output
    process.standardError = output
    try await withCheckedThrowingContinuation {
        (ended: CheckedContinuation<Void, any Error>) in
        process.terminationHandler = { _ in ended.resume() }
        do { try process.run() } catch { return ended.resume(throwing: error) }
        let helper = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 600) { [weak process] in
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

private final class CrashingMac {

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

    func run(
        _ command: String,
        dyingAt variable: String? = nil,
        _ value: String = "",
        skipping: Int = 0
    ) async throws -> Ending {
        var environment = [
            "RECALL_TEST_STORE": store.folder.path,
            "RECALL_TEST_LOCKED_KEYS": lockedKeys.path,
            "RECALL_TEST_SKIP_STEPS": String(skipping),
        ]
        if let variable { environment[variable] = value }
        return try await runHelper(
            [command, folder.path, keysFolder.path, go.path],
            environment
        )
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

    private func isEmpty(_ name: String) throws -> Bool {
        try EncryptedFileStore.size(of: folder.appendingPathComponent(name)) == 0
    }

    func reservedNames() throws -> Int {
        try DatabaseUpgrade.listBackups(in: folder).count { try isEmpty($0.name) }
    }

    func leftNothingBehind() throws -> Bool {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        guard try reservedNames() == 0 else { return false }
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
        .databaseCloned, .journalCloned, .nameReserved, .indexesRewritten, .copyRebuilt,
        .copySettled,
    ]

    @Test(arguments: HistoryBackup.Step.allCases.filter { $0 != .tablesDropped })
    func aCrashInTheFirstBackupKeepsTheHistory(step: HistoryBackup.Step) async throws {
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
        let isReserved =
            Self.beforeTheCopyIsNamed.contains(step)
            && step != .databaseCloned && step != .journalCloned
        #expect(try mac.reservedNames() == (isReserved ? 1 : 0))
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

    enum Trouble: String, CaseIterable, Sendable {
        case killed = "RECALL_TEST_DIE_AT_STEP"
        case diskFull = "RECALL_TEST_FULL_AT_STEP"
    }

    @Test(arguments: Trouble.allCases, [0, 1])
    func aCleaningCutShortLeavesNoHalfCleanCopy(trouble: Trouble, finishedCopies: Int)
        async throws
    {
        let old = try OldMac()
        let mac = try CrashingMac(old)
        let file = mac.folder.appendingPathComponent(RecallDatabase.fileName)

        let ending = try await mac.run(
            "back-up",
            dyingAt: trouble.rawValue,
            HistoryBackup.Step.indexesRewritten.rawValue,
            skipping: finishedCopies
        )

        switch trouble {
        case .killed: #expect(ending == .killed)
        case .diskFull:
            guard case .failed(let reason) = ending else {
                Issue.record("The backup did not notice the full disk")
                return
            }
            #expect(reason.contains("SQLite"))
            #expect(try mac.leftNothingBehind())
        }
        #expect(try EncryptedFileStore.size(of: file) > 0)
        let database = try mac.open()
        try expectSame(database, as: old.database)
        #expect(try hasTables(database) == (finishedCopies == 0 ? [] : Set(tables)))
        let copies = try mac.safetyCopies()
        #expect(copies.count == finishedCopies)
        for copy in copies { try expectSame(copy, as: old.database) }
        #expect(try await !mac.store.list().contains { $0.name.contains("/history/") })

        _ = try await mac.backup(of: database).run(now: backupDay)
        #expect(try mac.leftNothingBehind())
        #expect(try mac.safetyCopies().count == 1)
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

    @Test func aRestoreThatIsKilledOrRunsOutOfDiskFinishesOnTheNextTry() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: backupDay)
        _ = try old.database.deleteRecords(
            from: backupDay.addingTimeInterval(3),
            to: backupDay.addingTimeInterval(6)
        )
        try await old.backup().sendDeletions()
        let steps = HistoryRestore.Step.allCases.map(\.rawValue)
        let troubles: [(String, String)] =
            [0, 2, 4].map { ("RECALL_TEST_DIE_AT_CALL", String($0)) }
            + steps.map { ("RECALL_TEST_DIE_AT_STEP", $0) }
            + (["start"] + steps).map { ("RECALL_TEST_FULL_AT_STEP", $0) }
        for (variable, value) in troubles {
            let root = old.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let folder = root.appendingPathComponent("data", isDirectory: true)
            let keys = root.appendingPathComponent("keys", isDirectory: true)
            let go = root.appendingPathComponent("go")
            try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
            try Data().write(to: go)
            func restore(_ added: [String: String] = [:]) async throws -> Ending {
                let place = [
                    "RECALL_TEST_STORE": old.store.folder.path,
                    "RECALL_TEST_CODE": old.code.text,
                ]
                return try await runHelper(
                    ["restore", folder.path, keys.path, go.path],
                    place.merging(added) { $1 }
                )
            }
            func has(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }
            let last = HistoryRestore.Step.databaseKeySaved.rawValue
            let ending = try await restore([variable: value])
            switch ending {
            case .killed: #expect(variable != "RECALL_TEST_FULL_AT_STEP", "\(value)")
            case .failed: #expect(variable == "RECALL_TEST_FULL_AT_STEP", "\(value)")
            case .finished: #expect(variable == "RECALL_TEST_FULL_AT_STEP" && value == last)
            }
            let database = folder.appendingPathComponent(RecallDatabase.fileName)
            let key = keys.appendingPathComponent(KeyName.database.rawValue)
            #expect(!has(key) || has(database), "\(variable) \(value)")
            if value == last {
                #expect(has(key))
            } else {
                #expect(!has(key))
                #expect(try await restore() == .finished, "\(variable) \(value)")
            }

            let saved = SharedKeys()
            for name in [KeyName.database, .media] {
                let data = try Data(contentsOf: keys.appendingPathComponent(name.rawValue))
                _ = try saved.addKey(data, named: name)
            }
            let restored = try #require(
                try RecallDatabase.openExisting(in: folder, keyStore: saved)
            )
            try expectSame(restored, as: old.database)
            let settings = folder.appendingPathComponent("config.json")
            #expect(try Data(contentsOf: settings) == backupSettings)
        }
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
