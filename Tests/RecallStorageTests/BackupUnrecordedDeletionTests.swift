import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let day = backupDay

private func at(_ seconds: Double) -> Date { day.addingTimeInterval(seconds) }

private func firstClip(in old: OldMac) throws -> AudioSegment.Identity {
    try #require(
        try old.database.audioSegments.segments(from: .distantPast, to: .distantFuture).first?
            .identity
    )
}

private func restored(_ old: OldMac) async throws -> RecallDatabase {
    let new = old.newMac(UUID().uuidString)
    _ = try await new.restore(from: old.store).run(code: old.code)
    return try new.open()
}

@Suite struct BackupUnrecordedDeletionTests {
    @Test func soundAPauseDropsStaysGoneAndTakesNothingElseAlong() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let clip = try firstClip(in: old)

        try old.database.deleteDroppedSound([clip])

        #expect(try !old.database.mediaFilePaths().contains(clip.file))
        let record = try #require(try old.database.deletionsWaitingForBackup().first)
        #expect(record.rows == DeletedRows(audio: [clip.file]))
        #expect(record.namesOnlyItsRows)
        #expect(!old.database.hasPendingPurge)
        #expect(try !old.database.hasDeletionsNewerThanLastBackup())
        #expect(try old.database.hasDeletionsWaitingForBackup())
        try await old.backup().sendDeletions()
        try expectSame(try await restored(old), as: old.database)
    }

    @Test func aClipThatAPauseCutsStaysGoneAndItsOlderPartComesWithTheNextBackup() async throws {
        let old = try OldMac()
        let whole = try old.database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: "media/audio/day/waiting.m4a.enc",
                startedAt: at(10),
                endedAt: at(20),
                bytes: 1
            )
        )
        let clip = try #require(whole.identity)
        _ = try await old.backup().run(now: day)
        var part = whole
        part.id = nil
        part.file = "media/audio/day/older-part.m4a.enc"
        part.endedAt = whole.startedAt.addingTimeInterval(1)

        let (deleted, kept) = try old.database.deleteDroppedSound([clip], keeping: [clip: part])

        #expect(deleted.map(\.file) == [clip.file])
        #expect(kept[clip]?.file == part.file)
        #expect(try old.database.mediaFilePaths().contains(part.file))
        let record = try #require(try old.database.deletionsWaitingForBackup().first)
        #expect(record.rows == DeletedRows(audio: [clip.file]))
        try await old.backup().sendDeletions()
        let early = try await restored(old).mediaFilePaths()
        #expect(!early.contains(clip.file) && !early.contains(part.file))

        _ = try await old.backup().run(now: at(60))
        let later = try await restored(old).mediaFilePaths()
        #expect(!later.contains(clip.file) && later.contains(part.file))
    }

    @Test func soundDroppedWithoutABackupLeavesNoRecord() throws {
        let old = try OldMac()
        let clip = try firstClip(in: old)
        try old.database.deleteDroppedSound([clip])
        try old.database.deleteDroppedSound([clip])
        #expect(try !old.database.mediaFilePaths().contains(clip.file))
        #expect(try !Schema.hasTable("backup_line", in: old.database.database))
    }

    @Test func aPauseDuringAnUploadDoesNotStopItAndStillCounts() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let database = old.database
        let clip = try firstClip(in: old)
        let store = HookedStore(inner: old.store, onceAfter: "/part-000001") {
            try database.deleteDroppedSound([clip])
        }

        _ = try await old.backup(to: store).run(now: at(60))

        #expect(try database.deletionsWaitingForBackup().map(\.number) == [1])
        #expect(try await old.files().count { $0.hasSuffix("/manifest") } == 1)
        try expectSame(try await restored(old), as: database)
    }

    enum Trouble: CaseIterable, Sendable {
        case recordRefused, watchRefused, recordsGone, lineUnreadable

        var isLasting: Bool { self == .recordsGone || self == .lineUnreadable }

        func cause(in database: Database) throws {
            switch self {
            case .recordRefused:
                try database.execute(
                    """
                    CREATE TEMP TRIGGER refuse BEFORE INSERT ON main.backup_deletions
                    BEGIN SELECT RAISE(ABORT, 'refused'); END
                    """
                )
            case .watchRefused:
                try database.execute("CREATE TEMP TABLE backup_gone (kind TEXT)")
            case .recordsGone: try database.execute("DROP TABLE backup_deletions")
            case .lineUnreadable: try database.execute("UPDATE backup_line SET line = 'x'")
            }
        }

        func end(in database: Database) throws {
            switch self {
            case .recordRefused: try database.execute("DROP TRIGGER temp.refuse")
            case .watchRefused: try database.execute("DROP TABLE temp.backup_gone")
            case .recordsGone, .lineUnreadable: break
            }
        }
    }

    @Test func aMovedMacKeepsTheGapLeftByADeletionThatWasNotRecorded() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        try Trouble.recordRefused.cause(in: old.database.database)
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        try Trouble.recordRefused.end(in: old.database.database)
        _ = try old.database.deleteRecords(from: at(20), to: at(22))
        let folder = old.root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.copyItem(at: old.folder, to: folder)
        let moved = try RecallDatabase.open(in: folder, keyStore: old.keys)

        await #expect(throws: HistoryBackupError.deletionNotRecorded) {
            try await old.backup(from: moved, in: folder).sendDeletions()
        }

        #expect(try moved.deletionsWaitingForBackup().map(\.number) == [2])
        await #expect(throws: HistoryBackupError.deletionsUnreadable) {
            _ = try await restored(old)
        }
    }

    @Test func oneFailedReadIsNotTakenForDamage() throws {
        var looks = [true, false]
        #expect(!BackupLine.isDamagedTwice { looks.removeFirst() })
        #expect(looks.isEmpty)
        #expect(BackupLine.isDamagedTwice { true })
        let old = try OldMac()
        let missing = old.root.appendingPathComponent("not-there.sqlite")
        let key = try RecoveryKeys(from: old.keys).database
        #expect(!BackupLine.isDamaged(at: missing, key: key))
    }

    @Test(arguments: ["backup_line", "backup_started", "backup_deletions"])
    func aDamagedBackupTableNeverStopsADeletion(table: String) async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let folder = old.root.appendingPathComponent("damaged", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(RecallDatabase.fileName)
        let key = try RecoveryKeys(from: old.keys).database
        _ = try old.database.copyForBackup(to: file, key: key, freeBytes: { _ in .max })
        let (page, size) = try {
            let database = try Database(url: file, key: key, exclusive: true)
            let root = try database.prepare(
                "SELECT rootpage FROM sqlite_master WHERE name = '\(table)'"
            )
            let bytes = try database.prepare("PRAGMA page_size")
            _ = try #require(try root.step() && bytes.step())
            return (Int(root.int64(at: 0)), Int(bytes.int64(at: 0)))
        }()
        var bytes = try Data(contentsOf: file)
        bytes[(page - 1) * size + size / 2] ^= 1
        try bytes.write(to: file)

        let damaged = try RecallDatabase.open(in: folder, keyStore: old.keys)
        let before = try damaged.moments.count()
        let deleted = try damaged.deleteRecords(from: at(3), to: at(6))
        #expect(deleted.moments > 0 && deleted.backupRemovalPending)
        #expect(try damaged.moments.count() == before - deleted.moments)
        try damaged.database.execute("DROP TABLE free_pages_scrubbed")
        #expect(throws: HistoryBackupError.tablesDamaged) {
            _ = try damaged.scrubFreePagesOnceIfDue()
        }
        let again = try RecallDatabase.open(in: folder, keyStore: old.keys)
        #expect(try again.moments.count() == before - deleted.moments)
        await #expect(throws: HistoryBackupError.tablesDamaged) {
            _ = try await old.backup(from: again, in: folder).run(now: at(60))
        }
        try old.backup(from: again, in: folder).turnOffWithoutRemoving()
        try again.moments.insert(
            Moment(
                timestamp: at(90),
                appName: "Notes",
                bundleID: "com.example.notes",
                windowTitle: "After the damage",
                text: "still saved",
                source: .accessibility
            )
        )
        #expect(try again.moments.count() == before - deleted.moments + 1)
    }

    @Test(arguments: Trouble.allCases)
    func aDeletionThatCannotBeRecordedStillGoesAndTheNextBackupKnows(trouble: Trouble)
        async throws
    {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let files = try await old.files()
        try trouble.cause(in: old.database.database)

        let deleted = try old.database.deleteRecords(from: at(3), to: at(6))

        #expect(deleted.moments > 0 && deleted.purged && deleted.backupRemovalPending)
        #expect(try old.database.moments.count() == 40 - deleted.moments)
        try trouble.end(in: old.database.database)
        let left = try old.database.database.prepare("SELECT count(*) FROM sqlite_temp_master")
        #expect(try left.step() && left.int(at: 0) == 0)

        guard !trouble.isLasting else {
            await #expect(throws: (any Error).self) {
                try await old.backup().sendDeletions()
            }
            await #expect(throws: (any Error).self) {
                _ = try await old.backup().run(now: at(60))
            }
            #expect(try await old.files() == files)
            return
        }
        #expect(try old.database.hasDeletionsWaitingForBackup())
        #expect(try old.database.hasDeletionsNewerThanLastBackup())
        await #expect(throws: HistoryBackupError.deletionNotRecorded) {
            try await old.backup().sendDeletions()
        }
        _ = try await old.backup().run(now: at(60))
        #expect(try !old.database.hasDeletionsWaitingForBackup())
        try await old.backup().sendDeletions()
        try expectSame(try await restored(old), as: old.database)
    }

    @Test func aNewLineStillKnowsThatADeletionIsMissing() throws {
        let old = try OldMac()
        _ = try old.database.backupLine()
        _ = try old.database.deleteRecords(from: at(1), to: at(2))
        #expect(try !old.database.hasUnrecordedDeletion())
        try old.database.countUnrecordedDeletion()
        #expect(try old.database.hasUnrecordedDeletion())
        #expect(try old.database.leaveSharedLine().deletions == 2)
        #expect(try old.database.hasUnrecordedDeletion())
    }

    @Test func aRestoreStopsWhenALaterRecordShowsThatOneIsMissing() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        try old.database.countUnrecordedDeletion()
        _ = try old.database.deleteRecords(from: at(3), to: at(6))
        await #expect(throws: HistoryBackupError.deletionNotRecorded) {
            try await old.backup().sendDeletions()
        }
        await #expect(throws: HistoryBackupError.deletionsUnreadable) {
            _ = try await restored(old)
        }
        _ = try await old.backup().run(now: at(60))
        try expectSame(try await restored(old), as: old.database)
    }

    @Test func whatAnOlderRecallDeletedIsGoneFromTheNextBackup() async throws {
        let old = try OldMac()
        _ = try await old.backup().run(now: day)
        let line = try old.database.recordedLine()
        try old.database.inTransaction {
            _ = try old.database.moments.delete(from: at(3), to: at(6))
            try old.database.markPurgePending()
        }
        _ = try old.database.finishPendingPurge()
        #expect(try old.database.recordedLine() == line)

        _ = try await old.backup().run(now: at(60))

        #expect(try await restored(old).moments.count() == 37)
        #expect(try await old.files().count { $0.hasSuffix("/manifest") } == 1)
    }
}
