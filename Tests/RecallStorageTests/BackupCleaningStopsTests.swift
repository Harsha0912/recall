import Foundation
import RecallCore
import Testing
import os

@testable import RecallStorage

private let day = backupDay

private func addPins(_ count: Int, to database: RecallDatabase) throws {
    try database.database.execute(
        """
        WITH RECURSIVE numbers(n) AS (
            SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(count)
        )
        INSERT INTO pins (time, app, title)
        SELECT 1700000000 + n, 'Notes', 'Pin ' || n FROM numbers
        """
    )
}

private func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

@Suite struct BackupCleaningStopsTests {
    @Test func everyStepOfTheCleaningStopsHalfway() throws {
        let old = try OldMac()
        try addPins(20_000, to: old.database)
        let key = try #require(try old.keys.readKey(named: .database))
        let copy = old.root.appendingPathComponent("copy.db")
        _ = try old.database.copyForBackup(to: copy, key: key, freeBytes: plentyOfSpace)

        func clean(stoppingAt last: Int?) throws -> (
            checks: Int, before: [HistoryBackup.Step: Int]
        ) {
            let file = old.root.appendingPathComponent("\(UUID().uuidString).db")
            try FileManager.default.copyItem(at: copy, to: file)
            var checks = 0
            var before: [HistoryBackup.Step: Int] = [:]
            do {
                try RecallDatabase.clean(
                    file,
                    key: key,
                    leavingOut: [],
                    freeBytes: plentyOfSpace,
                    wanted: {
                        checks += 1
                        if checks == last { throw BackupStop.now }
                    },
                    reached: { before[$0] = checks }
                )
                #expect(last == nil)
            } catch BackupStop.now {
                #expect(checks == last)
            }
            #expect(!exists(URL(fileURLWithPath: file.path + "-clean")))
            return (checks, before)
        }

        let whole = try clean(stoppingAt: nil)
        let rewritten = try #require(whole.before[.indexesRewritten])
        let rebuilt = try #require(whole.before[.copyRebuilt])
        #expect(rewritten > 10 && rebuilt > rewritten + 10 && whole.checks > rebuilt + 10)
        #expect(try clean(stoppingAt: 3).before.isEmpty)
        #expect(try Set(clean(stoppingAt: rewritten + 3).before.keys) == [.indexesRewritten])
        #expect(
            try Set(clean(stoppingAt: rebuilt + 3).before.keys)
                == [.indexesRewritten, .copyRebuilt]
        )
    }

    @Test(.timeLimit(.minutes(5))) func aCancelledBackupStopsAndLeavesNothing() async throws {
        let old = try OldMac()
        let started = AsyncStream.makeStream(of: Void.self)
        let mayGoOn = DispatchSemaphore(value: 0)
        var backup = try old.backup()
        backup.reached = { step in
            #expect(step != .copyRebuilt)
            guard step == .indexesRewritten else { return }
            started.continuation.finish()
            mayGoOn.wait()
        }
        let job = backup
        let running = Task { try await job.run(now: day) }
        for await _ in started.stream {}
        running.cancel()
        mayGoOn.signal()

        await #expect(throws: CancellationError.self) { _ = try await running.value }

        let left = try FileManager.default.contentsOfDirectory(atPath: old.folder.path)
        #expect(!left.contains { $0 == "backup-staging" || $0.contains("-backup-2") })
        #expect(try !Schema.hasTable("backup_line", in: old.database.database))
        #expect(try await old.files().isEmpty)
        _ = try await old.backup().run(now: day)
    }

    @Test(.timeLimit(.minutes(5)))
    func recordingAndSearchGoOnWhileACopyIsCleanedOnItsOwnThread() async throws {
        let old = try OldMac()
        let database = old.database
        let other = try RecallDatabase.open(in: old.folder, keyStore: old.keys)
        other.database.setBusyTimeout(milliseconds: 0)
        let cleaning: [HistoryBackup.Step] = [.indexesRewritten, .copyRebuilt]
        let steps = OSAllocatedUnfairLock(initialState: [HistoryBackup.Step]())
        var backup = try old.backup()
        backup.reached = { step in
            guard cleaning.contains(step) || step == .nameReserved || step == .copySettled else {
                return
            }
            let isOnASharedThread = withUnsafeCurrentTask { $0 != nil }
            #expect(!isOnASharedThread)
            try other.moments.insert(makeMoment("violet", at: 1_700_000_000))
            let answered = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                if (try? database.moments.search("violet").isEmpty) == false { answered.signal() }
            }
            #expect(answered.wait(timeout: .now() + 60) == .success)
            steps.withLock { $0.append(step) }
        }

        _ = try await backup.run(now: day)

        let seen = steps.withLock { $0 }
        #expect(seen == [.nameReserved] + cleaning + [.copySettled] + cleaning)
        #expect(try database.moments.count() == 46)
    }

    @Test func aHalfRewrittenSearchIndexIsWholeInEveryCopy() async throws {
        let old = try OldMac()
        for number in 0..<60 {
            let words = (0..<150).map { "word\((number * 7_919 + $0 * 104_729) % 90_000)" }
            try old.database.moments.insert(
                makeMoment(words.joined(separator: " "), at: 1_700_000_000 + Double(number))
            )
        }
        func structure(in database: Database) throws -> SearchIndexStructure {
            try SearchIndexRewrite(database: database, index: Schema.searchIndexes[0]).structure()
        }
        let live = old.database.database
        #expect(throws: BackupStop.self) {
            try SearchIndexRewrite(database: live, index: Schema.searchIndexes[0], pages: 1)
                .run { _ in throw BackupStop.now }
        }
        #expect(try !structure(in: live).merges.isEmpty)

        _ = try await old.backup().run(now: day)

        #expect(try !structure(in: live).merges.isEmpty)
        let key = try #require(try old.keys.readKey(named: .database))
        let name = try #require(SafetyCopy.names(in: old.folder).first)
        let new = old.newMac()
        _ = try await new.restore(from: old.store).run(code: old.code)
        let restored = try new.open()
        let kept = try Database(
            url: old.folder.appendingPathComponent(name),
            key: key,
            creates: false
        )
        for database in [kept, restored.database] {
            let found = try structure(in: database)
            #expect(found.segments.count == 1 && found.merges.isEmpty)
            try database.execute(
                """
                INSERT INTO \(Schema.searchIndexes[0])(\(Schema.searchIndexes[0]), rank)
                VALUES ('integrity-check', 1)
                """
            )
        }
        try expectSame(restored, as: old.database)
    }

    @Test func openingACopyNeverMakesAFile() throws {
        let old = try OldMac()
        let key = try #require(try old.keys.readKey(named: .database))
        let missing = old.root.appendingPathComponent("missing.db")
        #expect(throws: StorageError.self) {
            try RecallDatabase.clean(
                missing,
                key: key,
                leavingOut: [],
                freeBytes: plentyOfSpace,
                wanted: {},
                reached: { _ in }
            )
        }
        #expect(!exists(missing))
        let live = old.folder.appendingPathComponent(RecallDatabase.fileName)
        try FileManager.default.moveItem(at: live, to: missing)
        #expect(throws: StorageError.self) { try old.database.requireKey(key) }
        #expect(!exists(live))
    }
}
