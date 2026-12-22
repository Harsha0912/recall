import Foundation
import RecallCore
import SQLCipher
import Testing

@testable import RecallStorage

private struct SlowHistory {
    let folder: URL
    let drive: SlowDrive
    let keys = InMemoryKeyStore()

    init() throws {
        folder = try makeTemporaryFolder("slow-drive")
        drive = try SlowDrive(folder: folder)
    }

    func open() throws -> RecallDatabase {
        try RecallDatabase.open(in: folder, keyStore: keys)
    }

    func cleanUp() {
        drive.remove()
        try? FileManager.default.removeItem(at: folder)
    }

    func expectWhole(_ count: Int) throws {
        let database = try open()
        #expect(try database.moments.count() == count)
        #expect(try database.audioSegments.segments(from: at(0), to: at(1e6)).count == count)
        #expect(try database.video.segments(from: at(0), to: at(1e6)).count == count)
        let check = try database.database.prepare("PRAGMA integrity_check")
        #expect(try check.step())
        #expect(check.string(at: 0) == "ok")
    }
}

private func at(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: seconds)
}

private func save(_ number: Int, in database: RecallDatabase) throws {
    let start = TimeInterval(number * 10)
    let text = (0..<400).map { "word\(number)x\($0)" }.joined(separator: " ")
    try database.moments.insert(makeMoment(text, at: start))
    _ = try database.audioSegments.insert(
        AudioSegment(
            stream: .mic,
            file: "media/audio/day/\(number).m4a.enc",
            startedAt: at(start),
            endedAt: at(start + 5),
            bytes: 100
        )
    )
    _ = try database.insertVideo(
        VideoSegment(
            displayID: 1,
            file: "media/video/day/\(number).mp4.enc",
            startedAt: at(start),
            endedAt: at(start + 5),
            bytes: 1_000,
            width: 64,
            height: 36
        ),
        frames: [PendingFrame(capturedAt: at(start + 1), offsetMilliseconds: 1_000)]
    )
}

private func saveInBackground(
    _ numbers: Range<Int>,
    in database: RecallDatabase
) -> Task<Void, any Error> {
    Task {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(
                    with: Result { for number in numbers { try save(number, in: database) } }
                )
            }
        }
    }
}

@Test func anotherProgramSavesWhileAMergeWaitsForTheDrive() async throws {
    let history = try SlowHistory()
    defer { history.cleanUp() }
    let first = try history.open()
    let second = try history.open()
    second.database.setBusyTimeout(milliseconds: 0)
    history.drive.hold(.database)

    let merging = saveInBackground(0..<200, in: first)
    #expect(try await history.drive.waitUntilStuck(.database))
    for number in 200..<220 { try save(number, in: second) }
    #expect(try second.moments.search("word210x1").count == 1)

    history.drive.release(.database)
    try await merging.value
    #expect(history.drive.fullFlushes(of: .database) > 0)
    try history.expectWhole(220)
}

@Test func aSaveRefusedWhileAnotherWaitsForTheDriveCanBeRepeated() async throws {
    let history = try SlowHistory()
    defer { history.cleanUp() }
    let first = try history.open()
    let second = try history.open()
    for number in 0..<3 { try save(number, in: first) }
    try first.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    second.database.setBusyTimeout(milliseconds: 0)
    history.drive.hold(.journal)

    let saving = saveInBackground(3..<4, in: first)
    #expect(try await history.drive.waitUntilStuck(.journal))
    #expect(throws: StorageError.self) { try save(4, in: second) }
    #expect(try second.moments.count() == 3)

    history.drive.release(.journal)
    try await saving.value
    try save(4, in: second)
    try history.expectWhole(5)
}

@Test func aDeleteFinishesOnASlowDrive() throws {
    let history = try SlowHistory()
    defer { history.cleanUp() }
    let database = try history.open()
    for number in 0..<10 { try save(number, in: database) }
    history.drive.take(0.1, for: .database)
    history.drive.take(0.1, for: .journal)

    let before = history.drive.fullFlushes(of: .database)

    #expect(try database.deleteRecords(from: at(0), to: at(49)).purged)

    #expect(history.drive.fullFlushes(of: .database) > before)
    #expect(!database.hasPendingPurge)
    #expect(try database.moments.search("word2x1").isEmpty)
    try history.expectWhole(5)
}

@Test func everySaveWaitsItsTurnOnASlowDrive() async throws {
    let history = try SlowHistory()
    defer { history.cleanUp() }
    let database = try history.open()
    try database.database.execute("PRAGMA wal_autocheckpoint = 60")
    history.drive.take(0.03, for: .database)
    history.drive.take(0.03, for: .journal)

    let savers = (0..<4).map { saveInBackground($0 * 10..<($0 + 1) * 10, in: database) }
    for saver in savers { try await saver.value }

    #expect(history.drive.fullFlushes(of: .database) > 5)
    #expect(history.drive.fullFlushes(of: .journal) > 0)
    try history.expectWhole(40)
}

@Test(arguments: [SQLITE_FULL, SQLITE_IOERR | (4 << 8)])
func aMergeThatFailsLosesNoSave(code: Int32) throws {
    let history = try SlowHistory()
    defer { history.cleanUp() }
    do {
        let database = try history.open()
        try database.database.execute("PRAGMA wal_autocheckpoint = 20")
        history.drive.fail(.database, with: code)
        for number in 0..<20 { try save(number, in: database) }
        #expect(history.drive.failedFlushes > 0)
        #expect(try database.moments.count() == 20)
    }
    history.drive.fail(.database, with: nil)
    let database = try history.open()
    for number in 20..<30 { try save(number, in: database) }
    try database.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    try history.expectWhole(30)
}

@Test func aSaveTheJournalRefusesIsReportedAndCanBeTriedAgain() throws {
    let history = try SlowHistory()
    defer { history.cleanUp() }
    let database = try history.open()
    for number in 0..<3 { try save(number, in: database) }
    try database.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")

    history.drive.fail(.journal, with: SQLITE_FULL)
    #expect(throws: StorageError.self) { try save(3, in: database) }
    #expect(history.drive.failedFlushes > 0)
    #expect(try database.moments.count() == 3)

    history.drive.fail(.journal, with: nil)
    try save(3, in: database)
    try history.expectWhole(4)
}
