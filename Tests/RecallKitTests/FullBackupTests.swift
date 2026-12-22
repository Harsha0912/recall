import Foundation
import RecallCore
import Testing

@testable import RecallDrive
@testable import RecallKit
@testable import RecallStorage

private let day = Date(timeIntervalSince1970: 1_800_000_000)
private let tables = ["backup_line", "backup_started", "backup_deletions"]

private final class TestKeys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private let store = InMemoryKeyStore()

    func readKey(named name: KeyName) throws -> Data? {
        try lock.withLock { try store.readKey(named: name) }
    }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        try lock.withLock { try store.addKey(key, named: name) }
    }
}

private struct LockedKeys: KeyStore {
    func readKey(named name: KeyName) throws -> Data? { throw CocoaError(.userCancelled) }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}

private final class BackedUpMac: @unchecked Sendable {
    let folder: URL
    let keys = TestKeys()
    let database: RecallDatabase
    let drive = FakeGoogleDrive()
    let code = RecoveryCode()

    init(moments: Int = 30) throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-full-backup-\(UUID().uuidString)", isDirectory: true)
        database = try RecallDatabase.open(in: folder, keyStore: keys)
        _ = try EncryptedFileStore.open(in: folder, keyStore: keys)
        for index in 0..<moments { try add(index) }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func add(_ index: Int) throws {
        try database.moments.insert(
            Moment(
                timestamp: day.addingTimeInterval(Double(index)),
                appName: "Notes",
                bundleID: "com.example.notes",
                windowTitle: "Window \(index)",
                text: "Harbor note \(index)",
                source: .accessibility
            )
        )
    }

    func backup() throws -> FullBackup {
        let drive = drive
        var backup = FullBackup(
            database: database,
            dataDirectory: folder,
            keys: try RecoveryKeys(from: keys),
            connect: { drive.client }
        )
        backup.sleep = { _ in }
        return backup
    }

    func state() throws -> FullBackupState? { try FullBackupState.load(in: folder) }

    func tableCount() throws -> Int {
        try tables.count { try Schema.hasTable($0, in: database.database) }
    }

    func restore(into folder: URL, keys: TestKeys) -> FullRestore {
        let drive = drive
        var restore = FullRestore(
            dataDirectory: folder,
            keyStore: keys,
            connect: { drive.client }
        )
        restore.sleep = { _ in }
        return restore
    }

    func restoredTitles() async throws -> Set<String> {
        let new = folder.appendingPathComponent("new-\(UUID().uuidString)", isDirectory: true)
        let newKeys = TestKeys()
        _ = try await restore(into: new, keys: newKeys).run(code: code)
        #expect(GoogleDriveSwitch.isOn(in: new))
        let database = try #require(
            try RecallDatabase.openExisting(in: new, keyStore: newKeys)
        )
        return try titles(in: database)
    }

    func titles(in database: RecallDatabase? = nil) throws -> Set<String> {
        Set(
            try (database ?? self.database).moments.search("harbor", limit: 500)
                .map(\.moment.windowTitle)
        )
    }
}

@Suite struct FullBackupTests {
    @Test func nothingIsSentUntilABackupRuns() async throws {
        let mac = try BackedUpMac()
        #expect(try !mac.backup().isDue(now: day))
        await #expect(throws: FullBackupError.off) { _ = try await mac.backup().run(now: day) }
        try await mac.backup().sendDeletions()
        #expect(try await mac.backup().turnOff() == 0)
        #expect(mac.drive.requests.isEmpty)
        #expect(try mac.state() == nil)

        try await mac.backup().turnOn(code: mac.code, now: day)

        #expect(mac.drive.files().isEmpty)
        #expect(try mac.tableCount() == 0)
        #expect(DatabaseUpgrade.backups(in: mac.folder).isEmpty)
        #expect(try mac.backup().isDue(now: day))
        await #expect(throws: FullBackupError.alreadyOn) {
            try await mac.backup().turnOn(code: RecoveryCode(), now: day)
        }
    }

    @Test func theHistoryComesBackWithOnlyDriveAndTheCode() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        #expect(try mac.state()?.lastFinishedAt == day)
        #expect(DatabaseUpgrade.backups(in: mac.folder).count == 1)
        #expect(try await mac.restoredTitles() == mac.titles())

        let away = try mac.database.deleteRecords(from: day, to: day.addingTimeInterval(5))
        #expect(away.backupRemovalPending)
        #expect(try mac.backup().isDue(now: day))
        try await mac.backup().sendDeletions()
        let left = try mac.titles()
        #expect(left.count == 25)
        #expect(try await mac.restoredTitles() == left)
    }

    @Test func aDeletedPageThatBeganBeforeThePeriodStaysGoneAfterADriveRestore() async throws {
        let mac = try BackedUpMac()
        let page = Moment(
            timestamp: day.addingTimeInterval(1_000),
            appName: "Notes",
            bundleID: "com.example.notes",
            windowTitle: "Long page",
            text: "Harbor page left open",
            source: .accessibility,
            updatedAt: day.addingTimeInterval(1_100)
        )
        try mac.database.moments.insert(page)
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        #expect(try await mac.restoredTitles().contains("Long page"))
        var longer = page
        longer.updatedAt = day.addingTimeInterval(2_000)
        #expect(try mac.database.moments.update(longer, replacing: page))

        _ = try mac.database.deleteRecords(
            from: day.addingTimeInterval(1_900),
            to: .distantFuture
        )
        try await mac.backup().sendDeletions()

        let left = try mac.titles()
        #expect(left.count == 30 && !left.contains("Long page"))
        #expect(try await mac.restoredTitles() == left)
    }

    @Test func nothingReadableReachesDrive() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        _ = try mac.database.deleteRecords(from: day, to: day.addingTimeInterval(5))
        try await mac.backup().sendDeletions()
        let keys = try RecoveryKeys(from: mac.keys)
        let secrets =
            [keys.database, keys.media, mac.code.secret]
            + ["Harbor", "Window", "com.example.notes", mac.code.text].map { Data($0.utf8) }
        for file in mac.drive.files() {
            for secret in secrets {
                #expect(file.data.range(of: secret) == nil)
                #expect(Data(file.name.utf8).range(of: secret) == nil)
            }
        }
        let saved = try Data(
            contentsOf: mac.folder.appendingPathComponent(FullBackupState.fileName)
        )
        for secret in secrets { #expect(saved.range(of: secret) == nil) }
    }

    @Test(arguments: ["error", "offline", "lost answer"])
    func anyRequestCanFailOnce(kind: String) async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        var number = 0
        while true {
            try mac.add(100 + number)
            let failing = number
            let hit = Flag()
            mac.drive.onRequest { asked, _ in
                guard asked == failing else { return nil }
                hit.set()
                return switch kind {
                case "error": .status(503)
                case "offline": .offline
                default: .lostAnswer
                }
            }
            let now = day.addingTimeInterval(Double(number + 1))
            _ = try await mac.backup().run(now: now)
            mac.drive.onRequest { _, _ in nil }
            let names = mac.drive.names()
            #expect(Set(names).count == names.count, "\(kind) \(failing)")
            #expect(names.count { $0.hasSuffix("/manifest") } == 1)
            guard hit.isSet || number == 0 else { break }
            number += 1
            try #require(number < 100)
        }
        #expect(number > 8)
        #expect(try await mac.restoredTitles() == mac.titles())
    }

    @Test func theNewestOfTwoFilesWithOneNameCounts() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let good = mac.drive.files()
        for file in good {
            try await mac.drive.client.delete(id: file.id)
            mac.drive.add(file.name, Data(repeating: 7, count: file.data.count))
            mac.drive.add(file.name, file.data)
        }
        #expect(try await mac.restoredTitles() == mac.titles())
        _ = try await mac.backup().run(now: day.addingTimeInterval(60))
        #expect(mac.drive.names().count { $0.hasSuffix("/manifest") } == 1)
        #expect(
            Set(mac.drive.names()).isDisjoint(
                with: good.map(\.name).filter {
                    $0.contains("/history/")
                }
            )
        )
    }

    @Test func anotherGoogleAccountIsNeverTouched() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let names = mac.drive.names()
        for name in names { mac.drive.add(name, Data("theirs".utf8), in: "second") }
        _ = try mac.database.deleteRecords(from: day, to: day.addingTimeInterval(5))

        mac.drive.signIn(as: "second")
        await #expect(throws: FullBackupError.otherAccount) {
            _ = try await mac.backup().run(now: day)
        }
        await #expect(throws: FullBackupError.otherAccount) {
            try await mac.backup().sendDeletions()
        }
        await #expect(throws: FullBackupError.otherAccount) {
            _ = try await mac.backup().turnOff()
        }
        #expect(mac.drive.files(in: "second").allSatisfy { $0.data == Data("theirs".utf8) })
        #expect(mac.drive.names(in: "second") == names)
        #expect(try mac.database.hasDeletionsWaitingForBackup())

        mac.drive.signIn(as: "first")
        #expect(try await mac.backup().turnOff() == 0)
        #expect(mac.drive.files().isEmpty)
    }

    @Test func switchingAccountsDuringAnUploadStopsIt() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        var number = 1
        while true {
            let drive = mac.drive
            let switching = number
            drive.signIn(as: "first")
            drive.onRequest { asked, _ in
                if asked == switching { drive.signIn(as: "second") }
                return nil
            }
            do {
                _ = try await mac.backup().run(now: day.addingTimeInterval(Double(number)))
                if drive.signedIn == "first" { break }
            } catch {
                #expect(drive.signedIn == "second")
            }
            #expect(drive.files(in: "second").isEmpty)
            number += 1
            try #require(number < 100)
        }
        #expect(number > 5)
        mac.drive.onRequest { _, _ in nil }
        #expect(try await mac.restoredTitles() == mac.titles())
    }

    @Test func aDriveWithoutRoomIsNotFilled() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        mac.drive.limit(to: 1_000)
        await #expect(throws: FullBackupError.self) { _ = try await mac.backup().run(now: day) }
        #expect(mac.drive.files().isEmpty)
        #expect(try mac.tableCount() == 0)
        #expect(try mac.state()?.driveIsNearlyFull == true)
        #expect(try mac.state()?.problem != nil)

        mac.drive.limit(to: 100_000_000)
        _ = try await mac.backup().run(now: day)
        #expect(try mac.state()?.driveIsNearlyFull == false)
        #expect(try mac.state()?.problem == nil)
        let used = Int64(mac.drive.files().reduce(0) { $0 + $1.data.count })
        mac.drive.limit(to: used + (try mac.backup().databaseBytes()) * 3 / 2)
        _ = try await mac.backup().run(now: day.addingTimeInterval(60))
        #expect(try mac.state()?.driveIsNearlyFull == true)
    }

    @Test func theLastSpaceCheckIsRetriedAndNeverGuessed() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let folder = mac.folder
        func run(_ minute: Double, failing faults: Int) async throws -> Bool? {
            let now = day.addingTimeInterval(minute * 60)
            let count = Counter()
            mac.drive.onRequest { _, what in
                guard what.hasSuffix("/about"),
                    (try? FullBackupState.load(in: folder))?.lastFinishedAt == now
                else { return nil }
                return count.next() <= faults ? .status(503) : nil
            }
            _ = try await mac.backup().run(now: now)
            #expect(count.next() > 1)
            return try mac.state()?.driveIsNearlyFull
        }
        let used = Int64(mac.drive.files().reduce(0) { $0 + $1.data.count })
        mac.drive.limit(to: used + (try mac.backup().databaseBytes()) * 3 / 2)
        #expect(try await run(1, failing: 4) == true)
        mac.drive.limit(to: 100_000_000)
        #expect(try await run(2, failing: 5) == true)
        #expect(try await run(3, failing: 1) == false)
        mac.drive.limit(to: used + (try mac.backup().databaseBytes()) * 3 / 2)
        #expect(try await run(4, failing: 0) == true)
        mac.drive.limit(to: nil)
        #expect(try await run(5, failing: 0) == false)
    }

    @Test func theLastSpaceCheckDoesNotWaitForALostConnectionAgain() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let isLost = Flag()
        let checks = Counter()
        mac.drive.onRequest { _, what in
            if what.hasPrefix("DELETE") { isLost.set() }
            guard isLost.isSet else { return nil }
            if what.hasSuffix("/about") { _ = checks.next() }
            return .offline
        }
        let waits = Counter()
        var backup = try mac.backup()
        backup.sleep = { _ in _ = waits.next() }
        let later = day.addingTimeInterval(60)
        #expect(try await !backup.run(now: later).leftovers.isEmpty)
        #expect(try mac.state()?.lastFinishedAt == later)
        #expect(checks.next() == 2)
        #expect(waits.next() == DriveBackupStore.waits.count + 1)
    }

    @Test(.timeLimit(.minutes(1))) func leavingTheBackupBehindNeverTouchesANewerOne() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let backup = try mac.backup()
        let running = try BackupStaging(in: mac.folder)
        let leaving = Task { try await backup.turnOffWithoutRemoving() }
        while try mac.state()?.isTurningOff != true {
            try await Task.sleep(for: .milliseconds(5))
        }
        let locked = try RecoveryKeys(from: mac.keys).locked(with: mac.code)
        let newer = FullBackupState(account: "account-first", lockedKeys: locked, turnedOnAt: day)
        try FullBackupState.change(in: mac.folder) { $0 = newer }
        running.finish()
        await #expect(throws: FullBackupError.off) { try await leaving.value }
        #expect(try mac.tableCount() == 3)
        #expect(try mac.state() == newer)
    }

    @Test func someoneWhoIsWaitingGetsAnAnswerAtOnce() async throws {
        let mac = try BackedUpMac()
        mac.drive.onRequest { _, _ in .offline }
        await #expect(throws: URLError.self) {
            try await mac.backup().turnOn(code: mac.code, now: day)
        }
        #expect(mac.drive.requests.count == 1)
        let new = mac.folder.appendingPathComponent("new", isDirectory: true)
        await #expect(throws: URLError.self) {
            _ = try await mac.restore(into: new, keys: TestKeys()).run(code: mac.code)
        }
        #expect(mac.drive.requests.count == 2)
        mac.drive.onRequest { _, _ in nil }
        try await mac.backup().turnOn(code: mac.code, now: day)
        mac.drive.onRequest { _, _ in .offline }
        await #expect(throws: URLError.self) { _ = try await mac.backup().turnOff() }
        #expect(mac.drive.requests.count == 4)
    }

    @Test func aDriveThatFillsUpKeepsTheLastBackup() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let titles = try mac.titles()
        try mac.add(200)
        let drive = mac.drive
        drive.onRequest { _, what in
            if what.hasPrefix("POST") { drive.limit(to: 1_000) }
            return nil
        }
        await #expect(throws: DriveError.driveFull) { _ = try await mac.backup().run(now: day) }
        drive.onRequest { _, _ in nil }
        #expect(try mac.state()?.driveIsNearlyFull == true)
        #expect(try await mac.restoredTitles() == titles)
    }

    @Test func turningOffRemovesOnlyTheFullBackup() async throws {
        let mac = try BackedUpMac()
        mac.drive.add("video/2027/01/15/a.mp4.enc", Data("recording".utf8))
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)

        mac.drive.onRequest { _, _ in .offline }
        await #expect(throws: URLError.self) { _ = try await mac.backup().turnOff() }
        #expect(try mac.state()?.isTurningOff == true)
        #expect(try mac.tableCount() == 3)
        #expect(try !mac.backup().isDue(now: .distantFuture))
        await #expect(throws: FullBackupError.turningOff) {
            _ = try await mac.backup().run(now: day)
        }
        await #expect(throws: FullBackupError.turningOff) {
            mac.drive.onRequest { _, _ in nil }
            try await mac.backup().turnOn(code: mac.code, now: day)
        }

        #expect(try await mac.backup().turnOff() == 0)
        #expect(mac.drive.names() == ["video/2027/01/15/a.mp4.enc"])
        #expect(try mac.state() == nil)
        #expect(try mac.tableCount() == 0)
    }

    @Test(.timeLimit(.minutes(1))) func turningOffStopsAnUploadThatIsRunning() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        mac.drive.hangUploads(true)
        let backup = try mac.backup()
        let running = Task { try await backup.run(now: day) }
        while !mac.drive.requests.contains(where: { $0.hasSuffix(" HANG") }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try mac.tableCount() == 3)
        let started = ContinuousClock.now
        #expect(try await mac.backup().turnOff() == 0)
        #expect(ContinuousClock.now - started < .seconds(20))
        await #expect(throws: FullBackupError.turningOff) { _ = try await running.value }
        #expect(!mac.drive.requests.contains { $0.contains(" PUT ") })
        #expect(mac.drive.files().isEmpty)
        #expect(try mac.tableCount() == 0)
        #expect(try mac.state() == nil)
    }

    @Test func aBackupFromBeforeItWasTurnedOffAndOnStops() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: RecoveryCode(), now: day)
        let backup = try mac.backup()
        let folder = mac.folder
        let locked = try RecoveryKeys(from: mac.keys).locked(with: mac.code)
        let newer = FullBackupState(account: "account-first", lockedKeys: locked, turnedOnAt: day)
        mac.drive.onRequest { _, what in
            if what == "GET /drive/v3/files" {
                try? FullBackupState.change(in: folder) { $0 = newer }
            }
            return nil
        }
        await #expect(throws: FullBackupError.off) { _ = try await backup.run(now: day) }
        #expect(mac.drive.files().isEmpty)
        #expect(try mac.state() == newer)

        mac.drive.onRequest { _, _ in nil }
        _ = try await mac.backup().run(now: day)
        #expect(try await mac.restoredTitles() == mac.titles())
    }

    @Test func anUnfinishedUploadDoesNotBlockTheNextBackup() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let puts = Counter()
        mac.drive.onRequest { _, what in
            what.hasPrefix("PUT") && puts.next() > 1 ? .offline : nil
        }
        await #expect(throws: URLError.self) { _ = try await mac.backup().run(now: day) }
        mac.drive.onRequest { _, _ in nil }
        #expect(mac.drive.names().count { $0.contains("/part-") } == 2)

        let used = Int64(mac.drive.files().reduce(0) { $0 + $1.data.count })
        mac.drive.limit(to: used + (try mac.backup().databaseBytes()) / 2)
        _ = try await mac.backup().run(now: day.addingTimeInterval(60))
        #expect(mac.drive.names().count { $0.contains("/part-") } == 1)
        #expect(try mac.state()?.lastFinishedAt == day.addingTimeInterval(60))
    }

    @Test func aDriveThatFillsUpIsEmptiedAgain() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let before = mac.drive.names()
        let puts = Counter()
        let drive = mac.drive
        drive.onRequest { _, what in
            if what.hasPrefix("PUT"), puts.next() == 2 { drive.limit(to: 1_000) }
            return nil
        }
        await #expect(throws: DriveError.driveFull) { _ = try await mac.backup().run(now: day) }
        #expect(drive.names() == before)
    }

    @Test func aSavedProblemHoldsNoAddress() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        let address = "https://www.googleapis.com/upload?upload_id=secret"
        let error = URLError(
            .timedOut,
            userInfo: [NSURLErrorFailingURLStringErrorKey: address]
        )
        mac.drive.onRequest { _, what in what.hasPrefix("PUT") ? .error(error) : nil }
        await #expect(throws: URLError.self) { _ = try await mac.backup().run(now: day) }
        #expect(try mac.state()?.problem == "Recall could not reach Google Drive.")
        let saved = try Data(
            contentsOf: mac.folder.appendingPathComponent(FullBackupState.fileName)
        )
        #expect(saved.range(of: Data("upload_id".utf8)) == nil)
        let path = CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "/private/secret"])
        #expect(!FullBackup.plainText(path).contains("secret"))

        #expect(try !mac.backup().isDue(now: day.addingTimeInterval(59 * 60)))
        #expect(try mac.backup().isDue(now: day.addingTimeInterval(61 * 60)))
    }

    @Test func aLostConnectionIsNotWaitedForAtEveryFile() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let waits = Counter()
        var backup = try mac.backup()
        backup.sleep = { _ in _ = waits.next() }
        mac.drive.onRequest { _, what in what.hasPrefix("DELETE") ? .offline : nil }
        await #expect(throws: HistoryBackupError.cannotRemoveOldFiles) {
            _ = try await backup.turnOff()
        }
        #expect(waits.next() == DriveBackupStore.waits.count + 1)
    }

    @Test func turningOffSaysWhenTheBackupIsMissing() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        for file in mac.drive.files() { try await mac.drive.client.delete(id: file.id) }
        await #expect(throws: HistoryBackupError.backupNotFound) {
            _ = try await mac.backup().turnOff()
        }
        #expect(try mac.state()?.isTurningOff == true)
        #expect(try mac.tableCount() == 3)
        #expect(try await mac.backup().turnOff(evenIfNotFound: true) == 0)
        #expect(try mac.state() == nil)
        #expect(try mac.tableCount() == 0)
    }

    @Test func aClosedGoogleAccountDoesNotKeepTheBackupOnForever() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let names = mac.drive.names()
        mac.drive.onRequest { _, _ in .status(401) }
        await #expect(throws: DriveError.signedOut) {
            _ = try await mac.backup().turnOff(evenIfNotFound: true)
        }
        #expect(try mac.tableCount() == 3)
        try await mac.backup().turnOffWithoutRemoving()
        #expect(try mac.state() == nil)
        #expect(try mac.tableCount() == 0)
        #expect(mac.drive.names() == names)
        #expect(try mac.titles().count == 30)
    }

    @Test func aFailedRestoreLeavesDriveAsItWas() async throws {
        let mac = try BackedUpMac()
        let new = mac.folder.appendingPathComponent("new", isDirectory: true)
        await #expect(throws: (any Error).self) {
            _ = try await mac.restore(into: new, keys: TestKeys()).run(code: mac.code)
        }
        #expect(!GoogleDriveSwitch.isOn(in: new))
    }

    @Test func aRefusedRestoreNeverTurnsOnRecordings() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let other = try BackedUpMac(moments: 2)
        let seen = Flag()
        mac.drive.onRequest { _, _ in
            if GoogleDriveSwitch.isOn(in: other.folder) { seen.set() }
            return nil
        }
        for code in [RecoveryCode(), mac.code] {
            await #expect(throws: (any Error).self) {
                _ = try await mac.restore(into: other.folder, keys: other.keys).run(code: code)
            }
            #expect(!GoogleDriveSwitch.isOn(in: other.folder))
        }
        #expect(!seen.isSet)
        #expect(try other.titles().count == 2)
    }

    @Test func recordingsStayOffUntilTheRestoredFileIsMoved() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-switch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.appendingPathComponent(RecallDatabase.fileName)
        let staged = folder.appendingPathComponent("staged")
        try Data("new".utf8).write(to: staged)
        try GoogleDriveSwitch.turnOn(whenPlaced: staged, in: folder)
        #expect(!GoogleDriveSwitch.isOn(in: folder))
        try Data("other".utf8).write(to: database)
        #expect(!GoogleDriveSwitch.isOn(in: folder))
        try FileManager.default.removeItem(at: database)
        try FileManager.default.moveItem(at: staged, to: database)
        #expect(GoogleDriveSwitch.isOn(in: folder))
        GoogleDriveSwitch.settle(in: folder)
        try FileManager.default.copyItem(at: database, to: staged)
        try FileManager.default.removeItem(at: database)
        try FileManager.default.moveItem(at: staged, to: database)
        #expect(GoogleDriveSwitch.isOn(in: folder))
    }

    @Test func recordingsTurnOnExactlyWhenTheRestoredHistoryIsInPlace() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        for (step, isOn) in [
            (HistoryRestore.Step.settingsSaved, false), (.databasePlaced, true),
            (.mediaKeySaved, true),
        ] {
            let new = mac.folder.appendingPathComponent("new-\(step)", isDirectory: true)
            let keys = TestKeys()
            var restore = mac.restore(into: new, keys: keys)
            restore.reached = { reached in
                if reached == step { throw CocoaError(.userCancelled) }
            }
            await #expect(throws: CocoaError.self) { _ = try await restore.run(code: mac.code) }
            #expect(GoogleDriveSwitch.isOn(in: new) == isOn, "\(step)")
            _ = try await mac.restore(into: new, keys: keys).run(code: mac.code)
            #expect(GoogleDriveSwitch.isOn(in: new))
            try GoogleDriveSwitch.set(false, in: new)
            #expect(!GoogleDriveSwitch.isOn(in: new))
        }
    }

    @Test func aRestoredHistoryIsNotBackedUpToAnotherAccountUnasked() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        for leaves in [false, true] {
            let new = mac.folder.appendingPathComponent("new-\(leaves)", isDirectory: true)
            let keys = TestKeys()
            mac.drive.signIn(as: "first")
            _ = try await mac.restore(into: new, keys: keys).run(code: mac.code)
            let database = try #require(try RecallDatabase.openExisting(in: new, keyStore: keys))
            let drive = mac.drive
            var backup = FullBackup(
                database: database,
                dataDirectory: new,
                keys: try RecoveryKeys(from: keys),
                connect: { drive.client }
            )
            backup.sleep = { _ in }
            drive.signIn(as: "second")
            await #expect(throws: FullBackupError.restoredFromElsewhere) {
                try await backup.turnOn(code: mac.code, now: day)
            }
            #expect(try database.restoredBackup() != nil)
            #expect(try FullBackupState.load(in: new) == nil)
            #expect(drive.files(in: "second").isEmpty)
            if leaves {
                try await backup.turnOn(code: mac.code, now: day, leavingOldBackup: true)
                #expect(try database.restoredBackup() == nil)
            } else {
                drive.signIn(as: "first")
                try await backup.turnOn(code: mac.code, now: day)
                #expect(try database.restoredBackup() != nil)
            }
        }
    }

    @Test(arguments: ["on", "turning off", "damaged"])
    func backupSettingsFromAnEarlierHistoryDoNotSurviveARestore(_ leftover: String) async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let new = mac.folder.appendingPathComponent("new", isDirectory: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        let file = new.appendingPathComponent(FullBackupState.fileName)
        if leftover == "damaged" {
            try Data("{".utf8).write(to: file)
        } else {
            let keys = try RecoveryKeys(from: mac.keys)
            let locked = try keys.locked(with: RecoveryCode())
            try FullBackupState.change(in: new) {
                $0 = FullBackupState(
                    account: "account-second",
                    lockedKeys: locked,
                    turnedOnAt: day,
                    isTurningOff: leftover == "turning off"
                )
            }
        }
        let keys = TestKeys()
        await #expect(throws: (any Error).self) {
            _ = try await mac.restore(into: new, keys: keys).run(code: RecoveryCode())
        }
        #expect(FileManager.default.fileExists(atPath: file.path))

        _ = try await mac.restore(into: new, keys: keys).run(code: mac.code)

        #expect(!FileManager.default.fileExists(atPath: file.path))
        let database = try #require(try RecallDatabase.openExisting(in: new, keyStore: keys))
        let drive = mac.drive
        var backup = FullBackup(
            database: database,
            dataDirectory: new,
            keys: try RecoveryKeys(from: keys),
            connect: { drive.client }
        )
        backup.sleep = { _ in }
        _ = try database.deleteRecords(from: day, to: day.addingTimeInterval(5))
        #expect(try database.hasDeletionsWaitingForBackup())
        let later = day.addingTimeInterval(600)
        try await backup.turnOn(code: mac.code, now: later)
        _ = try await backup.run(now: later)
        #expect(try !database.hasDeletionsWaitingForBackup())
        #expect(drive.names(in: "second").isEmpty)
        let titles = try await mac.restoredTitles()
        #expect(titles == Set((5..<30).map { "Window \($0)" }))
    }

    @Test func aMacThatOnlyLostItsKeysKeepsItsBackupOn() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let new = mac.folder.appendingPathComponent("new", isDirectory: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        _ = try mac.database.copyForBackup(
            to: new.appendingPathComponent(RecallDatabase.fileName),
            key: RecoveryKeys(from: mac.keys).database
        )
        let state = try #require(try mac.state())
        try FullBackupState.change(in: new) { $0 = state }

        let restored = try await mac.restore(into: new, keys: TestKeys()).run(code: mac.code)

        #expect(restored.madeAt == nil)
        #expect(try FullBackupState.load(in: new) == state)
    }

    @Test func aBackupThatStoppedIsNoticed() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        let hour: TimeInterval = 60 * 60
        #expect(try mac.state()?.isStale(now: day.addingTimeInterval(71 * hour)) == false)
        #expect(try mac.state()?.isStale(now: day.addingTimeInterval(73 * hour)) == true)
        _ = try await mac.backup().run(now: day.addingTimeInterval(73 * hour))
        #expect(try mac.state()?.isStale(now: day.addingTimeInterval(74 * hour)) == false)
        #expect(try !mac.backup().isDue(now: day.addingTimeInterval(96 * hour)))
        #expect(try mac.backup().isDue(now: day.addingTimeInterval(97 * hour)))
    }

    @Test func askingForABackupDoesNotWaitForTheDayOrTheHour() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let soon = day.addingTimeInterval(60)
        #expect(try !mac.backup().isDue(now: soon))
        try FullBackup.askForBackup(in: mac.folder)
        #expect(try mac.backup().isDue(now: soon))
        mac.drive.onRequest { _, _ in .offline }
        await #expect(throws: URLError.self) { _ = try await mac.backup().run(now: soon) }
        mac.drive.onRequest { _, _ in nil }
        #expect(try !mac.backup().isDue(now: soon))
        try FullBackup.askForBackup(in: mac.folder)
        #expect(try mac.backup().isDue(now: soon))
        _ = try await mac.backup().run(now: soon)
        #expect(try !mac.backup().isDue(now: soon))
    }

    @Test func unreadableBackupSettingsCanBeTurnedOff() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let names = mac.drive.names()
        let requests = mac.drive.requests.count
        await #expect(throws: FullBackupError.alreadyOn) {
            try await mac.backup().turnOffUnreadable()
        }
        #expect(try mac.tableCount() == 3)
        #expect(try mac.state() != nil)

        try Data("{".utf8).write(
            to: mac.folder.appendingPathComponent(FullBackupState.fileName)
        )
        await #expect(throws: DecodingError.self) { _ = try await mac.backup().run(now: day) }
        await #expect(throws: DecodingError.self) { _ = try await mac.backup().turnOff() }
        await #expect(throws: FullBackupError.unreadableSettings) {
            try await mac.backup().turnOn(code: mac.code, now: day)
        }
        try await mac.backup().turnOffUnreadable()
        #expect(try mac.state() == nil)
        #expect(try mac.tableCount() == 0)
        #expect(mac.drive.names() == names)
        #expect(mac.drive.requests.count == requests)
        #expect(try mac.titles().count == 30)
        #expect(try await mac.restoredTitles() == mac.titles())
    }

    @Test func onlyAMacWithNoHistoryAndNoKeysIsFresh() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-fresh-\(UUID().uuidString)", isDirectory: true)
        #expect(FullRestore.isFreshMac(dataDirectory: folder, keyStore: TestKeys()))
        let mac = try BackedUpMac(moments: 1)
        #expect(!FullRestore.isFreshMac(dataDirectory: mac.folder, keyStore: TestKeys()))
        #expect(!FullRestore.isFreshMac(dataDirectory: folder, keyStore: mac.keys))
        #expect(!FullRestore.isFreshMac(dataDirectory: folder, keyStore: LockedKeys()))
    }

    @Test func deletingRecordingsFromDriveLeavesTheFullBackup() async throws {
        let mac = try BackedUpMac()
        mac.drive.add("video/2027/01/15/a.mp4.enc", Data("recording".utf8))
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        let backup = mac.drive.names().filter { $0.hasPrefix("backup/") }
        #expect(!backup.isEmpty)
        try await MediaArchiver.deleteRecordings(from: mac.drive.client)
        #expect(mac.drive.names() == backup)
        #expect(try await mac.restoredTitles() == mac.titles())
    }

    @Test func aDeleteIsSentRightAfterAFailedBackup() async throws {
        let mac = try BackedUpMac()
        try await mac.backup().turnOn(code: mac.code, now: day)
        _ = try await mac.backup().run(now: day)
        #expect(try mac.database.newestDeletionWaiting() == nil)
        _ = try mac.database.deleteRecords(from: day, to: day.addingTimeInterval(5))
        let first = try #require(try mac.database.newestDeletionWaiting())
        mac.drive.onRequest { _, _ in .offline }
        await #expect(throws: URLError.self) { _ = try await mac.backup().run(now: day) }
        mac.drive.onRequest { _, _ in nil }
        let soon = day.addingTimeInterval(5 * 60)
        #expect(try !mac.backup().isDue(now: soon))
        #expect(try mac.database.newestDeletionWaiting() == first)

        try await mac.backup().sendDeletions()
        let left = try mac.titles()
        #expect(left.count == 25)
        #expect(try await mac.restoredTitles() == left)
        _ = try mac.database.deleteRecords(
            from: day.addingTimeInterval(10),
            to: day.addingTimeInterval(12)
        )
        #expect(try mac.database.newestDeletionWaiting() != first)
    }

    @Test func recordingsNotSafelyOnDriveAreCounted() async throws {
        let mac = try BackedUpMac()
        let media = try EncryptedFileStore.open(in: mac.folder, keyStore: mac.keys)
        var files: [String] = []
        for index in 0..<4 {
            let start = day.addingTimeInterval(Double(index) * 60)
            let sound = Data("sound \(index)".utf8)
            let file = try media.write(
                sound,
                kind: .audio,
                startedAt: start,
                fileExtension: "m4a"
            )
            files.append(file)
            _ = try mac.database.audioSegments.insert(
                AudioSegment(
                    stream: .mic,
                    file: file,
                    startedAt: start,
                    endedAt: start.addingTimeInterval(30),
                    bytes: sound.count
                )
            )
        }
        let archiver = MediaArchiver(
            drive: mac.drive.client,
            mediaFolder: MediaFolder(dataDirectory: mac.folder)
        )
        let later = day.addingTimeInterval(600)
        func waiting() async throws -> Int {
            let count = try await archiver.count(in: mac.database, finishedBefore: later)
            #expect(count.missing == 0)
            return count.waiting
        }
        #expect(try await waiting() == 4)
        mac.drive.add(files[0], Data("cut".utf8))
        #expect(try await waiting() == 4)
        for file in files[1...] {
            mac.drive.add(file, try Data(contentsOf: mac.folder.appendingPathComponent(file)))
        }
        #expect(try await waiting() == 4)
        let checked = try await archiver.backUp(mac.database, finishedBefore: later)
        #expect(checked.alreadyThere.count == 3 && checked.badCopies == [files[0]])
        #expect(try await waiting() == 1)
        #expect(
            try await archiver.count(in: mac.database, finishedBefore: day) == RecordingsCount()
        )

        for file in files {
            try FileManager.default.removeItem(at: mac.folder.appendingPathComponent(file))
        }
        #expect(
            try await archiver.count(in: mac.database, finishedBefore: later) == RecordingsCount()
        )
        mac.drive.signIn(as: "second")
        let other = MediaArchiver(
            drive: mac.drive.client,
            mediaFolder: MediaFolder(dataDirectory: mac.folder)
        )
        #expect(
            try await other.count(in: mac.database, finishedBefore: later)
                == RecordingsCount(missing: 4)
        )
        mac.drive.onRequest { _, _ in .offline }
        await #expect(throws: URLError.self) {
            _ = try await other.count(in: mac.database, finishedBefore: later)
        }
    }

    @Test func onlyACopyWithTheSameContentCountsAsSafelyOnDrive() async throws {
        let mac = try BackedUpMac()
        let media = try EncryptedFileStore.open(in: mac.folder, keyStore: mac.keys)
        let file = try media.write(
            Data("sound".utf8),
            kind: .audio,
            startedAt: day,
            fileExtension: "m4a"
        )
        _ = try mac.database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: file,
                startedAt: day,
                endedAt: day.addingTimeInterval(30),
                bytes: 5
            )
        )
        let url = mac.folder.appendingPathComponent(file)
        let whole = try Data(contentsOf: url)
        let later = day.addingTimeInterval(600)
        func archiver() -> MediaArchiver {
            MediaArchiver(
                drive: mac.drive.client,
                mediaFolder: MediaFolder(dataDirectory: mac.folder)
            )
        }
        func count() async throws -> RecordingsCount {
            try await archiver().count(in: mac.database, finishedBefore: later)
        }

        let sent = try await archiver().backUp(mac.database, finishedBefore: later)
        #expect(sent.uploaded == [file])
        #expect(try await count() == RecordingsCount())

        #expect(removexattr(url.path, SavedChecksum.attribute, 0) == 0)
        #expect(try await count() == RecordingsCount(waiting: 1))
        _ = try await archiver().backUp(mac.database, finishedBefore: later)
        #expect(try await count() == RecordingsCount())

        var wrong = whole
        wrong[wrong.count / 2] ^= 1
        mac.drive.signIn(as: "second")
        mac.drive.add(file, wrong)
        #expect(try await count() == RecordingsCount(waiting: 1))
        let checked = try await archiver().backUp(mac.database, finishedBefore: later)
        #expect(checked.badCopies == [file])
        #expect(try await count() == RecordingsCount(waiting: 1))
    }

    @Test func videoThatNeverLeavesThisMacIsNotCountedAsMissing() async throws {
        let mac = try BackedUpMac()
        let media = try EncryptedFileStore.open(in: mac.folder, keyStore: mac.keys)
        let end = day.addingTimeInterval(300)
        let file = try media.write(
            Data("movie".utf8),
            kind: .video,
            startedAt: day,
            fileExtension: "mp4"
        )
        _ = try mac.database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: file,
                startedAt: day,
                endedAt: end,
                bytes: 5,
                width: 64,
                height: 36
            ),
            frames: [PendingFrame(capturedAt: day, offsetMilliseconds: 0)]
        )
        mac.drive.add(file, try Data(contentsOf: mac.folder.appendingPathComponent(file)))
        let writer = CoverageWriter(database: mac.database, files: LazyMediaFiles { media })
        _ = try writer.saveLocalOnly(
            movie: Data("local".utf8),
            displayID: 1,
            startedAt: day,
            endedAt: end,
            width: 64,
            height: 36,
            evidence: SegmentEvidence(
                session: CaptureSessionID(),
                slots: [
                    CoverageSlot(
                        start: day,
                        end: day.addingTimeInterval(0.5),
                        state: .fresh(offsetMilliseconds: 0, source: .stream),
                        restriction: .localOnly(.addressUnknown),
                        affectedWindows: [7],
                        apps: nil
                    )
                ]
            )
        )
        #expect(try mac.database.video.segments(from: day, to: end).count == 2)
        let later = day.addingTimeInterval(600)
        func count(_ database: RecallDatabase, in folder: URL) async throws -> RecordingsCount {
            try await MediaArchiver(
                drive: mac.drive.client,
                mediaFolder: MediaFolder(dataDirectory: folder)
            ).count(in: database, finishedBefore: later)
        }
        _ = try await MediaArchiver(
            drive: mac.drive.client,
            mediaFolder: MediaFolder(dataDirectory: mac.folder)
        ).backUp(mac.database, finishedBefore: later)
        #expect(try await count(mac.database, in: mac.folder) == RecordingsCount())

        try await mac.backup().turnOn(code: mac.code, now: later)
        _ = try await mac.backup().run(now: later)
        let new = mac.folder.appendingPathComponent("new", isDirectory: true)
        let keys = TestKeys()
        _ = try await mac.restore(into: new, keys: keys).run(code: mac.code)
        let database = try #require(try RecallDatabase.openExisting(in: new, keyStore: keys))
        #expect(try database.video.segments(from: day, to: end).count == 2)
        #expect(try await count(database, in: new) == RecordingsCount())

        mac.drive.signIn(as: "second")
        #expect(try await count(database, in: new) == RecordingsCount(missing: 1))
    }

    @Test func onlyPassingFaultsAreRetried() {
        for error in [
            DriveError.driveFull, .signedOut, .accountChanged, .http(status: 404),
        ] {
            #expect(!DriveBackupStore.isPassing(error))
        }
        for status in [403, 408, 429, 500, 503] {
            #expect(DriveBackupStore.isPassing(DriveError.http(status: status)))
        }
        #expect(DriveBackupStore.isPassing(URLError(.timedOut)))
        #expect(!DriveBackupStore.isPassing(URLError(.cancelled)))
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() { lock.withLock { value = true } }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}
