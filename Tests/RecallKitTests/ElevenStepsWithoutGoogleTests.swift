import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallDrive
@testable import RecallKit
@testable import RecallStorage

private let now = DeleteRig.now
private let deletedPage = "golf"
private let keptPages = ["delta", "echo", "foxtrot"]
private let hoursAgo = ["delta": 27.0, "echo": 6.0, "foxtrot": 3.0, deletedPage: 0.2]

private final class StepKeys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private let store = InMemoryKeyStore()

    func readKey(named name: KeyName) throws -> Data? {
        try lock.withLock { try store.readKey(named: name) }
    }

    func addKey(_ key: Data, named name: KeyName) throws -> Bool {
        try lock.withLock { try store.addKey(key, named: name) }
    }
}

private final class StepCopy: @unchecked Sendable {
    let folder: URL
    let keys = StepKeys()
    let drive: FakeGoogleDrive
    private(set) var opened: RecallDatabase?

    init(_ drive: FakeGoogleDrive) {
        self.drive = drive
        folder = temporaryFolder("recall-eleven-steps")
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var database: RecallDatabase { get throws { try #require(opened) } }
    var recordings: MediaFolder { MediaFolder(dataDirectory: folder) }

    func quit() { opened = nil }

    func reopen() throws {
        opened = try #require(try RecallDatabase.openExisting(in: folder, keyStore: keys))
    }

    func makeHistory() throws {
        opened = try RecallDatabase.open(in: folder, keyStore: keys)
        for (name, hours) in hoursAgo {
            try addPage(name, at: now.addingTimeInterval(-hours * 3_600))
        }
    }

    @discardableResult
    func addPage(_ name: String, at time: Date, bytes: Int = 4_096) throws -> String {
        try database.moments.insert(
            Moment(
                timestamp: time,
                appName: "Drive test",
                bundleID: "test.drive",
                windowTitle: "Made-up \(name)",
                text: "drivetest \(name)",
                source: .accessibility
            )
        )
        let file = try EncryptedFileStore.open(in: folder, keyStore: keys).write(
            Data(repeating: 7, count: bytes),
            kind: .video,
            startedAt: time,
            fileExtension: "mp4"
        )
        _ = try database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: file,
                startedAt: time,
                endedAt: time.addingTimeInterval(5),
                bytes: bytes,
                width: 2,
                height: 2
            ),
            frames: [
                PendingFrame(capturedAt: time.addingTimeInterval(1), offsetMilliseconds: 1_000)
            ],
            showing: []
        )
        try addSound(name, at: time)
        return file
    }

    private func addSound(_ name: String, at time: Date) throws {
        let sound = Data("sound of \(name)".utf8)
        let file = try EncryptedFileStore.open(in: folder, keyStore: keys).write(
            sound,
            kind: .audio,
            startedAt: time,
            fileExtension: "m4a"
        )
        let saved = try database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: file,
                startedAt: time,
                endedAt: time.addingTimeInterval(20),
                bytes: sound.count
            )
        )
        try database.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: saved.id,
                stream: .mic,
                startedAt: time,
                endedAt: time.addingTimeInterval(20),
                speaker: "Made-up speaker",
                text: "spoken \(name)"
            )
        )
    }

    func addText(_ title: String, pages: Int, from time: Date) throws {
        for page in 0..<pages {
            let words = (0..<1_500).map { "word\(($0 * 7_919 + page * 104_729) % 900_000)" }
            try database.moments.insert(
                Moment(
                    timestamp: time.addingTimeInterval(Double(page) * 60),
                    appName: "Drive test",
                    bundleID: "test.drive",
                    windowTitle: "Made-up \(title) \(page)",
                    text: words.joined(separator: " "),
                    source: .accessibility
                )
            )
        }
    }

    func countText(_ title: String) throws -> Int {
        try database.moments.moments(from: .distantPast, to: .distantFuture)
            .count { $0.windowTitle.hasPrefix("Made-up \(title) ") }
    }

    func has(_ name: String) throws -> Bool {
        try database.moments.search("drivetest \(name)", limit: 20)
            .contains { $0.moment.windowTitle == "Made-up \(name)" }
    }

    func recording(of name: String) throws -> String {
        let time = now.addingTimeInterval(-(try #require(hoursAgo[name])) * 3_600)
        let found = try database.video.segments(
            from: time.addingTimeInterval(-1),
            to: time.addingTimeInterval(1)
        )
        try #require(found.count == 1)
        return found[0].file
    }

    func sound(of name: String) throws -> String {
        let time = now.addingTimeInterval(-(try #require(hoursAgo[name])) * 3_600)
        let found = try database.audioSegments.segments(
            from: time.addingTimeInterval(-1),
            to: time.addingTimeInterval(1)
        )
        try #require(found.count == 1)
        return found[0].file
    }

    func isHere(_ file: String) throws -> Bool {
        FileManager.default.fileExists(atPath: try recordings.url(for: file).path)
    }

    func play(_ name: String) async throws {
        let file = try recording(of: name)
        _ = try await #require(try backup().player()).restore(file)
        let store = try EncryptedFileStore.open(in: folder, keyStore: keys)
        #expect(try store.read(file) == Data(repeating: 7, count: 4_096), "\(name)")
        let sound = try sound(of: name)
        _ = try await #require(try backup().player()).restore(sound)
        #expect(try store.read(sound) == Data("sound of \(name)".utf8), "\(name)")
    }

    func backup() throws -> FullBackup {
        let drive = drive
        var backup = FullBackup(
            database: try database,
            dataDirectory: folder,
            keys: try RecoveryKeys(from: keys),
            connect: { drive.client }
        )
        backup.sleep = { _ in }
        return backup
    }

    func copyRecordings() async throws {
        let report = try await backup().copyRecordings(finishedBefore: now)
        #expect(report.problem == nil)
    }

    func backUpEverything(with code: RecoveryCode) async throws {
        try await backup().turnOn(code: code, now: now)
        _ = try await backup().run(now: now)
        try await copyRecordings()
        let state = try #require(try FullBackupState.load(in: folder))
        #expect(state.completeThrough(now: now) == now)
    }

    func deleteTheLastHour() throws {
        let report = try RecentDeleter(database: try database, mediaFolder: recordings)
            .deleteLast(minutes: 60, now: now)
        #expect(report.records.moments == 1)
        #expect(report.records.backupRemovalPending)
        #expect(try !has(deletedPage))
    }

    func sendTheDelete() async throws {
        try await backup().sendDeletions()
        try await copyRecordings()
    }

    func restore(with code: RecoveryCode) async throws {
        let drive = drive
        var restore = FullRestore(
            dataDirectory: folder,
            keyStore: keys,
            connect: { drive.client }
        )
        restore.sleep = { _ in }
        _ = try await restore.run(code: code)
        try reopen()
    }

    func removeTheOlderBackup() async throws {
        do {
            try await backup().removeOldMacsBackup()
        } catch FullBackupError.oldMacHoldsMore(let extras) {
            Issue.record("Recall asked about \(extras), which the real test didn't")
        }
    }
}

@Suite struct ElevenStepsWithoutGoogleTests {
    private let drive = FakeGoogleDrive()
    private let code = RecoveryCode()

    private func copyWithABackup() async throws -> StepCopy {
        let first = StepCopy(drive)
        try first.makeHistory()
        try #require(drive.names().isEmpty)
        try await first.backUpEverything(with: code)
        return first
    }

    private func restored() async throws -> StepCopy {
        let new = StepCopy(drive)
        try await new.restore(with: code)
        return new
    }

    private func expectTheDeleteToHold(in new: StepCopy) throws {
        #expect(try !new.has(deletedPage))
        for name in keptPages { #expect(try new.has(name), "\(name)") }
    }

    @Test func allElevenSteps() async throws {
        let first = try await copyWithABackup()
        let golf = [try first.recording(of: deletedPage), try first.sound(of: deletedPage)]
        for file in golf { #expect(drive.names().contains { $0.hasSuffix(file) }) }

        try first.deleteTheLastHour()
        try await first.sendTheDelete()
        for file in golf { #expect(!drive.names().contains { $0.hasSuffix(file) }) }
        first.quit()

        let empty = StepCopy(drive)
        await #expect(throws: RecoveryKeysError.wrongCode) {
            try await empty.restore(with: RecoveryCode())
        }
        #expect(try empty.keys.readKey(named: .database) == nil)
        #expect(try empty.keys.readKey(named: .media) == nil)
        try await empty.restore(with: code)

        let older = Set(drive.files().map(\.id))
        try await empty.backUpEverything(with: code)
        #expect(older.isSubset(of: drive.files().map(\.id)))

        try expectTheDeleteToHold(in: empty)
        #expect(try !empty.isHere(empty.recording(of: "delta")))
        try await empty.play("delta")

        let newer = drive.files().filter { !older.contains($0.id) }
        #expect(newer.compactMap { RecordingName($0.name) }.count == 2 * keptPages.count)
        try await empty.removeTheOlderBackup()
        let left = drive.files()
        #expect(left.map(\.id) == newer.map(\.id))
        #expect(left.map(\.data) == newer.map(\.data))

        for name in ["echo", "foxtrot"] {
            #expect(try !empty.isHere(empty.recording(of: name)), "\(name)")
            try await empty.play(name)
        }

        _ = try await empty.backup().turnOff()
        #expect(drive.names().isEmpty)
        try expectTheDeleteToHold(in: empty)
        try first.reopen()
        try expectTheDeleteToHold(in: first)
    }

    @Test func aDeleteIsSentAfterRecallQuitTooEarly() async throws {
        let first = try await copyWithABackup()
        try first.deleteTheLastHour()
        first.quit()
        #expect(try await restored().has(deletedPage))

        try first.reopen()
        #expect(try first.database.hasDeletionsWaitingForBackup())
        try await first.sendTheDelete()
        try expectTheDeleteToHold(in: try await restored())
    }

    @Test func aDeleteMadeOfflineIsSentOnceDriveIsBack() async throws {
        let first = try await copyWithABackup()
        drive.onRequest { _, _ in .offline }
        try first.deleteTheLastHour()
        await #expect(throws: (any Error).self) { try await first.backup().sendDeletions() }
        #expect(try FullBackupState.load(in: first.folder)?.deletionProblem != nil)
        #expect(try first.database.hasDeletionsWaitingForBackup())

        drive.onRequest { _, _ in nil }
        try await first.sendTheDelete()
        #expect(try FullBackupState.load(in: first.folder)?.deletionProblem == nil)
        try expectTheDeleteToHold(in: try await restored())
    }

    @Test(arguments: [false, true])
    func aDeleteOnARestoredMacSaysWhatTheOlderBackupKeeps(hasOwnBackup: Bool) async throws {
        let first = try await copyWithABackup()
        first.quit()
        let new = try await restored()
        var source = try #require(RestoredBackup.load(in: new.folder))
        source.restoredAt = now
        try source.save(in: new.folder)
        if hasOwnBackup { try await new.backUpEverything(with: code) }

        let report = try RecentDeleter(database: new.database, mediaFolder: new.recordings)
            .deleteLast(minutes: 60, now: now)
        #expect(report.records.moments == 1)
        #expect(report.records.backupRemovalPending == hasOwnBackup)
        let kept = hasOwnBackup ? BackupLeft.sourceNote : BackupLeft.sourceNoteWhileOff
        #expect(report.summary.contains(kept))
        let pending = "Removal from your full backup is pending."
        #expect(report.summary.contains(pending) == hasOwnBackup)
        #expect(try !new.has(deletedPage))
    }

    private func limit(
        on copy: StepCopy,
        at time: Date,
        text: Bool,
        removing: (StoreSizes) -> Int64
    )
        throws -> RetentionPolicy
    {
        _ = try copy.database.purgeDeletedContent()
        let sizes = try StorageUsage.measure(
            dataDirectory: copy.folder,
            database: copy.database,
            now: time,
            growth: false
        ).sizes
        return RetentionPolicy(
            videoDays: 3_650,
            audioDays: 3_650,
            textDays: 3_650,
            budgetBytes: sizes.total - sizes.backups - removing(sizes),
            deletesOldTextWhenFull: text
        )
    }

    private func cleanUp(_ copy: StepCopy, at time: Date, _ limit: RetentionPolicy) throws
        -> BudgetReport
    {
        let job = RetentionJob(
            database: try copy.database,
            mediaFolder: copy.recordings,
            policy: limit
        )
        return try #require(try job.run(now: time).budget)
    }

    @Test(arguments: [false, true])
    func aCleanupForSpaceKeepsWhatIsOnlyInTheBackup(hasOwnBackup: Bool) async throws {
        let first = try await copyWithABackup()
        first.quit()
        let new = try await restored()
        var source = try #require(RestoredBackup.load(in: new.folder))
        source.restoredAt = now.addingTimeInterval(-120)
        try source.save(in: new.folder)
        if hasOwnBackup { try await new.backUpEverything(with: code) }
        let hotel = try new.addPage("hotel", at: now.addingTimeInterval(-60), bytes: 3_000_000)
        let onlyOnDrive = try keptPages.map(new.recording) + keptPages.map(new.sound)
        for file in onlyOnDrive { #expect(try !new.isHere(file)) }

        let later = now.addingTimeInterval(2 * 24 * 3_600)
        let limit = try limit(on: new, at: later, text: false) { _ in 1_000_000 }
        let report = try cleanUp(new, at: later, limit)
        #expect(report.videoSegments.map(\.file) == [hotel])

        let files = try new.database.mediaFilePaths()
        for file in onlyOnDrive { #expect(files.contains(file), "\(file)") }
        for name in keptPages { try await new.play(name) }
    }

    @Test(arguments: [false, true])
    func aCleanupForSpaceKeepsAnOldRecordingThatWasPlayed(hasOwnBackup: Bool) async throws {
        let day: TimeInterval = 24 * 3_600
        let first = StepCopy(drive)
        try first.makeHistory()
        let old = now.addingTimeInterval(-5 * day)
        let india = try first.addPage("india", at: old, bytes: 3_000_000)
        try await first.backUpEverything(with: code)
        first.quit()
        let new = try await restored()
        var source = try #require(RestoredBackup.load(in: new.folder))
        source.restoredAt = now
        try source.save(in: new.folder)
        if hasOwnBackup { try await new.backUpEverything(with: code) }
        _ = try await #require(try new.backup().player()).restore(india)
        let hotel = try new.addPage("hotel", at: now.addingTimeInterval(60), bytes: 1_000_000)
        func onDrive() throws -> Bool {
            let line = try #require(try new.database.currentBackupLine())
            let of = hasOwnBackup ? line.id : try #require(line.source)
            return drive.names().compactMap(RecordingName.init)
                .contains { $0.line == of && $0.file == india }
        }
        func expectItStays() async throws {
            if hasOwnBackup { try await new.copyRecordings() }
            #expect(try new.isHere(india) && new.database.mediaFilePaths().contains(india))
            #expect(try new.has("india") && onDrive())
        }
        let later = now.addingTimeInterval(3 * day)

        let little = try limit(on: new, at: later, text: false) { _ in 1_000 }
        let nothing = try cleanUp(new, at: later, little)
        #expect(nothing.videoSegments.isEmpty && nothing.audioSegments.isEmpty)
        try await expectItStays()

        let more = try limit(on: new, at: later, text: false) { _ in 3_500_000 }
        #expect(try cleanUp(new, at: later, more).videoSegments.map(\.file) == [hotel])
        try await expectItStays()

        let everything = try limit(on: new, at: later, text: true) { $0.total - 1 }
        #expect(try cleanUp(new, at: later, everything).textRecords == 0)
        try await expectItStays()

        let deleted = try RecentDeleter(database: new.database, mediaFolder: new.recordings)
            .delete(from: old.addingTimeInterval(-1), to: old.addingTimeInterval(30))
        #expect(deleted.records.videoSegments.map(\.file) == [india])
        #expect(try !new.isHere(india) && !new.has("india"))
        if hasOwnBackup { try await new.sendTheDelete() }
        #expect(try onDrive() != hasOwnBackup)
    }

    @Test(arguments: [nil, 7])
    func aSmallerMacKeepsTheSecondWeekUnlessALimitWasSet(days: Int?) async throws {
        let first = StepCopy(drive)
        try first.makeHistory()
        let old = now.addingTimeInterval(-10 * 24 * 3_600)
        let india = try first.addPage("india", at: old)
        try await first.backUpEverything(with: code)
        first.quit()
        let new = try await restored()
        var config = RecallConfig(dataDirectory: new.folder)
        config.visualRecord.retentionDays = days
        let policy = RetentionPolicy.resolve(config: config, hardware: .light)

        _ = try cleanUp(new, at: now, policy)

        #expect(try new.database.mediaFilePaths().contains(india) == (days == nil))
        #expect(try new.database.mediaFilePaths().contains(new.recording(of: "delta")))
        let other = RecallConfig(dataDirectory: first.folder)
        #expect(RetentionPolicy.resolve(config: other, hardware: .light).videoDays == 7)
    }

    @Test(arguments: [false, true], [1, 3])
    func aCleanupOfOldTextStopsAtWhatIsOnlyInTheBackup(hasOwnBackup: Bool, quarters: Int64)
        async throws
    {
        let day: TimeInterval = 24 * 3_600
        let first = StepCopy(drive)
        try first.makeHistory()
        try first.addText("older", pages: 20, from: now.addingTimeInterval(-6 * day))
        let video = try first.addPage("india", at: now.addingTimeInterval(-5 * day))
        try first.addText("newer", pages: 20, from: now.addingTimeInterval(-4 * day))
        try await first.backUpEverything(with: code)
        first.quit()
        let new = try await restored()
        if hasOwnBackup { try await new.backUpEverything(with: code) }
        #expect(try !new.isHere(video))

        let limit = try limit(on: new, at: now, text: true) { $0.text / 4 * quarters }
        let report = try cleanUp(new, at: now, limit)
        #expect((report.textRecords > 0) == (quarters == 1))
        #expect(
            report.summary.contains("may be only in your Google Drive backup") == (quarters == 3)
        )

        #expect(try new.database.mediaFilePaths().contains(video))
        #expect(try new.has("india"))
        #expect(try new.countText("newer") == 20)
        if hasOwnBackup {
            try await new.copyRecordings()
            let line = try #require(try new.database.currentBackupLine()).id
            let own = drive.names().compactMap(RecordingName.init).filter { $0.line == line }
            #expect(own.map(\.file).contains(video))
        }
        _ = try await #require(try new.backup().player()).restore(video)
        #expect(try new.isHere(video))
    }
}
